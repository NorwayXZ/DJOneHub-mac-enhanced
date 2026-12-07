package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"mime/multipart"
	"net"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"time"

	"github.com/gorilla/websocket"
	"github.com/pion/webrtc/v4"
	"github.com/pion/webrtc/v4/pkg/media"
)

const (
	aiWebRTCMaxRespBytes       = 1 << 20 // 1 MiB cap on upstream HTTP responses and WS frames
	aiWebRTCDisconnectGrace    = 3 * time.Second
	aiWebRTCDNSLookupTimeout   = 5 * time.Second
)

type aiWebRTCInit struct {
	Mode    string          `json:"mode"`     // "realtime" or "translation"
	BaseURL string          `json:"base_url"` // e.g. "https://api.openai.com"
	APIKey  string          `json:"api_key"`
	Session json.RawMessage `json:"session"`
}

// Optional test seams (default to stdlib implementations).
var (
	aiWebRTCLookupIPAddr = func(ctx context.Context, host string) ([]net.IPAddr, error) {
		return net.DefaultResolver.LookupIPAddr(ctx, host)
	}
	aiWebRTCDialTimeout = 10 * time.Second
)

var aiWebRTCSTUNServers = []webrtc.ICEServer{
	{
		URLs: []string{
			"stun:stun.l.google.com:19302",
			"stun:stun.cloudflare.com:3478",
		},
	},
}

var aiWebRTCUpgrader = websocket.Upgrader{
	ReadBufferSize:  8192,
	WriteBufferSize: 8192,
	CheckOrigin:     checkAIWebRTCOrigin,
}

// checkAIWebRTCOrigin allows native non-browser clients (no Origin header) and
// same-host browser origins, while rejecting cross-origin or mismatched-port
// browser WebSocket upgrades.
func checkAIWebRTCOrigin(r *http.Request) bool {
	if strings.EqualFold(strings.TrimSpace(r.Header.Get("Sec-Fetch-Site")), "cross-site") {
		return false
	}
	origin := strings.TrimSpace(r.Header.Get("Origin"))
	if origin == "" {
		return true
	}
	u, err := url.Parse(origin)
	if err != nil || u.Host == "" {
		return false
	}
	if u.Scheme != "http" && u.Scheme != "https" {
		return false
	}
	return strings.EqualFold(u.Host, strings.TrimSpace(r.Host))
}

var (
	cgnatPrefix = mustParseCIDR("100.64.0.0/10")
	benchPrefix = mustParseCIDR("198.18.0.0/15")
	ietfPrefix  = mustParseCIDR("192.0.0.0/24")
	resvPrefix  = mustParseCIDR("240.0.0.0/4")
	zeroPrefix  = mustParseCIDR("0.0.0.0/8")
)

func mustParseCIDR(s string) *net.IPNet {
	_, n, err := net.ParseCIDR(s)
	if err != nil {
		panic(err)
	}
	return n
}

func isBlockedSSRFIP(ip net.IP) bool {
	if ip == nil {
		return true
	}
	if ip4 := ip.To4(); ip4 != nil {
		ip = ip4
	}
	if ip.IsLoopback() ||
		ip.IsPrivate() ||
		ip.IsLinkLocalUnicast() ||
		ip.IsLinkLocalMulticast() ||
		ip.IsMulticast() ||
		ip.IsUnspecified() ||
		ip.Equal(net.IPv4bcast) {
		return true
	}
	if ip.To4() != nil {
		if cgnatPrefix.Contains(ip) ||
			benchPrefix.Contains(ip) ||
			ietfPrefix.Contains(ip) ||
			resvPrefix.Contains(ip) ||
			zeroPrefix.Contains(ip) {
			return true
		}
	}
	return false
}

func isBlockedSSRFHostname(host string) bool {
	h := strings.ToLower(strings.TrimSuffix(strings.TrimSpace(host), "."))
	if h == "" || h == "localhost" {
		return true
	}
	for _, suffix := range []string{".localhost", ".local", ".internal", ".home.arpa", ".localdomain"} {
		if strings.HasSuffix(h, suffix) {
			return true
		}
	}
	return false
}

// validateAIWebRTCBaseURL normalizes and validates cfg.BaseURL against SSRF.
// Only HTTPS URLs resolving exclusively to public unicast IPs are permitted.
func validateAIWebRTCBaseURL(ctx context.Context, raw string) (string, error) {
	base := strings.TrimRight(strings.TrimSpace(raw), "/")
	if base == "" {
		base = "https://api.openai.com"
	}
	if strings.HasSuffix(base, "/v1") {
		base = strings.TrimSuffix(base, "/v1")
	}
	u, err := url.Parse(base)
	if err != nil {
		return "", fmt.Errorf("无效的 base_url：%w", err)
	}
	if !strings.EqualFold(u.Scheme, "https") {
		return "", errors.New("base_url 必须使用 https://")
	}
	if u.User != nil {
		return "", errors.New("base_url 不能包含内嵌凭据")
	}
	if u.RawQuery != "" || u.Fragment != "" {
		return "", errors.New("base_url 不能包含查询参数或片段")
	}
	host := u.Hostname()
	if isBlockedSSRFHostname(host) {
		return "", fmt.Errorf("禁止访问本地或内网地址：%s", host)
	}
	if ip := net.ParseIP(host); ip != nil {
		if isBlockedSSRFIP(ip) {
			return "", fmt.Errorf("禁止访问私有/环回/保留 IP：%s", host)
		}
		return base, nil
	}
	lookupCtx, cancel := context.WithTimeout(ctx, aiWebRTCDNSLookupTimeout)
	defer cancel()
	addrs, err := aiWebRTCLookupIPAddr(lookupCtx, host)
	if err != nil {
		return "", fmt.Errorf("无法解析上游域名 %s：%w", host, err)
	}
	if len(addrs) == 0 {
		return "", fmt.Errorf("上游域名 %s 无解析记录", host)
	}
	for _, addr := range addrs {
		if isBlockedSSRFIP(addr.IP) {
			return "", fmt.Errorf("上游域名 %s 解析到受限内网地址", host)
		}
	}
	return base, nil
}

// newSSRFProtectedHTTPClient builds an HTTP client that re-verifies resolved
// IPs right before dialing (preventing DNS rebinding) and blocks unsafe redirects.
func newSSRFProtectedHTTPClient(timeout time.Duration) *http.Client {
	dialer := &net.Dialer{
		Timeout:   aiWebRTCDialTimeout,
		KeepAlive: 30 * time.Second,
	}
	transport := &http.Transport{
		Proxy:                 http.ProxyFromEnvironment,
		ForceAttemptHTTP2:     true,
		MaxIdleConns:          8,
		IdleConnTimeout:       30 * time.Second,
		TLSHandshakeTimeout:   10 * time.Second,
		ExpectContinueTimeout: 1 * time.Second,
		DialContext: func(ctx context.Context, network, addr string) (net.Conn, error) {
			host, port, err := net.SplitHostPort(addr)
			if err != nil {
				return nil, err
			}
			if isBlockedSSRFHostname(host) {
				return nil, fmt.Errorf("blocked SSRF host %q", host)
			}
			if ip := net.ParseIP(host); ip != nil {
				if isBlockedSSRFIP(ip) {
					return nil, fmt.Errorf("blocked SSRF IP %q", host)
				}
				return dialer.DialContext(ctx, network, net.JoinHostPort(ip.String(), port))
			}
			addrs, err := aiWebRTCLookupIPAddr(ctx, host)
			if err != nil {
				return nil, err
			}
			var lastErr error
			for _, ipAddr := range addrs {
				if isBlockedSSRFIP(ipAddr.IP) {
					return nil, fmt.Errorf("blocked SSRF resolved IP for %q", host)
				}
			}
			for _, ipAddr := range addrs {
				conn, derr := dialer.DialContext(ctx, network, net.JoinHostPort(ipAddr.IP.String(), port))
				if derr == nil {
					return conn, nil
				}
				lastErr = derr
			}
			if lastErr != nil {
				return nil, lastErr
			}
			return nil, fmt.Errorf("no dialable IP for %q", host)
		},
	}
	return &http.Client{
		Timeout:   timeout,
		Transport: transport,
		CheckRedirect: func(_ *http.Request, _ []*http.Request) error {
			return errors.New("上游 API 不允许跨地址重定向")
		},
	}
}

func readBoundedBody(r io.Reader, limit int64) ([]byte, error) {
	if limit <= 0 {
		limit = aiWebRTCMaxRespBytes
	}
	data, err := io.ReadAll(io.LimitReader(r, limit+1))
	if err != nil {
		return nil, err
	}
	if int64(len(data)) > limit {
		return nil, fmt.Errorf("上游响应超过 %d 字节上限", limit)
	}
	return data, nil
}

// aiWebRTCBridgeAPI bridges a localhost WebSocket from the macOS/Windows UI to
// a real UDP/ICE/DTLS/SRTP WebRTC PeerConnection against OpenAI's
// /v1/realtime/calls or /v1/realtime/translations/calls endpoint.
//
// Wire format over the local WebSocket after the initial JSON config frame:
//   - Binary frames: raw 20 ms Opus packets (48 kHz mono/stereo)
//   - Text frames:   OpenAI oai-events DataChannel JSON (or {"_bridge":...} control)
func aiWebRTCBridgeAPI(w http.ResponseWriter, r *http.Request) {
	ws, err := aiWebRTCUpgrader.Upgrade(w, r, nil)
	if err != nil {
		return
	}
	ws.SetReadLimit(aiWebRTCMaxRespBytes)
	defer ws.Close()

	var wsMu sync.Mutex
	sendWS := func(msgType int, payload []byte) error {
		wsMu.Lock()
		defer wsMu.Unlock()
		_ = ws.SetWriteDeadline(time.Now().Add(5 * time.Second))
		return ws.WriteMessage(msgType, payload)
	}
	sendBridgeError := func(msg string) {
		b, _ := json.Marshal(map[string]any{"_bridge": "error", "message": msg})
		_ = sendWS(websocket.TextMessage, b)
	}

	_ = ws.SetReadDeadline(time.Now().Add(10 * time.Second))
	mt, rawInit, err := ws.ReadMessage()
	if err != nil || mt != websocket.TextMessage {
		sendBridgeError("缺少 WebRTC 初始化参数")
		return
	}
	_ = ws.SetReadDeadline(time.Time{})

	var cfg aiWebRTCInit
	if err := json.Unmarshal(rawInit, &cfg); err != nil {
		sendBridgeError("WebRTC 初始化参数无效：" + err.Error())
		return
	}
	cfg.APIKey = strings.TrimSpace(cfg.APIKey)
	if cfg.APIKey == "" {
		sendBridgeError("未提供 OpenAI API Key")
		return
	}
	if cfg.Mode == "" {
		cfg.Mode = "realtime"
	}

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	// Start the WebSocket read pump immediately after handshake config so that
	// if Swift closes the socket (e.g. 9 s timeout), ctx cancels right away and
	// aborts in-flight DNS/ICE/SDP upstream work instead of running for 36 s.
	var (
		dcMu         sync.Mutex
		dcReady      bool
		dc           *webrtc.DataChannel
		queuedEvents []string
		localTrackMu sync.RWMutex
		localTrack   *webrtc.TrackLocalStaticSample
	)

	readDone := make(chan struct{})
	go func() {
		defer close(readDone)
		defer cancel()
		for {
			msgType, payload, rerr := ws.ReadMessage()
			if rerr != nil {
				return
			}
			switch msgType {
			case websocket.BinaryMessage:
				if len(payload) > 0 {
					localTrackMu.RLock()
					tr := localTrack
					localTrackMu.RUnlock()
					if tr != nil {
						_ = tr.WriteSample(media.Sample{
							Data:     payload,
							Duration: 20 * time.Millisecond,
						})
					}
				}
			case websocket.TextMessage:
				text := string(payload)
				dcMu.Lock()
				if dcReady && dc != nil {
					ch := dc
					dcMu.Unlock()
					_ = ch.SendText(text)
				} else if len(queuedEvents) < 64 {
					queuedEvents = append(queuedEvents, text)
					dcMu.Unlock()
				} else {
					dcMu.Unlock()
				}
			}
		}
	}()
	defer func() {
		cancel()
		_ = ws.Close()
		<-readDone
	}()

	base, err := validateAIWebRTCBaseURL(ctx, cfg.BaseURL)
	if err != nil {
		sendBridgeError("WebRTC 上游地址被拒绝：" + err.Error())
		return
	}

	startedAt := time.Now()
	me := &webrtc.MediaEngine{}
	if err := me.RegisterCodec(webrtc.RTPCodecParameters{
		RTPCodecCapability: webrtc.RTPCodecCapability{
			MimeType:    webrtc.MimeTypeOpus,
			ClockRate:   48000,
			Channels:    2,
			SDPFmtpLine: "minptime=10;useinbandfec=1",
		},
		PayloadType: 111,
	}, webrtc.RTPCodecTypeAudio); err != nil {
		sendBridgeError("注册 Opus 编解码失败：" + err.Error())
		return
	}

	api := webrtc.NewAPI(webrtc.WithMediaEngine(me))
	pc, err := api.NewPeerConnection(webrtc.Configuration{
		ICEServers: aiWebRTCSTUNServers,
	})
	if err != nil {
		sendBridgeError("创建 WebRTC 连接失败：" + err.Error())
		return
	}
	defer pc.Close()

	track, err := webrtc.NewTrackLocalStaticSample(
		webrtc.RTPCodecCapability{
			MimeType:  webrtc.MimeTypeOpus,
			ClockRate: 48000,
			Channels:  2,
		},
		"audio",
		"djonehub",
	)
	if err != nil {
		sendBridgeError("创建本地音频轨道失败：" + err.Error())
		return
	}
	if _, err := pc.AddTrack(track); err != nil {
		sendBridgeError("绑定本地音频轨道失败：" + err.Error())
		return
	}
	localTrackMu.Lock()
	localTrack = track
	localTrackMu.Unlock()

	dataChannel, err := pc.CreateDataChannel("oai-events", nil)
	if err != nil {
		sendBridgeError("创建数据通道失败：" + err.Error())
		return
	}
	dcMu.Lock()
	dc = dataChannel
	dcMu.Unlock()

	dataChannel.OnOpen(func() {
		dcMu.Lock()
		dcReady = true
		pending := queuedEvents
		queuedEvents = nil
		dcMu.Unlock()

		for _, ev := range pending {
			_ = dataChannel.SendText(ev)
		}
		readyMsg, _ := json.Marshal(map[string]any{
			"_bridge": "ready",
			"ice_ms":  time.Since(startedAt).Milliseconds(),
		})
		_ = sendWS(websocket.TextMessage, readyMsg)
	})
	dataChannel.OnMessage(func(msg webrtc.DataChannelMessage) {
		if ctx.Err() != nil {
			return
		}
		if err := sendWS(websocket.TextMessage, msg.Data); err != nil {
			cancel()
		}
	})
	dataChannel.OnClose(func() {
		cancel()
	})

	pc.OnTrack(func(remote *webrtc.TrackRemote, _ *webrtc.RTPReceiver) {
		for ctx.Err() == nil {
			pkt, _, err := remote.ReadRTP()
			if err != nil {
				return
			}
			if len(pkt.Payload) == 0 {
				continue
			}
			if err := sendWS(websocket.BinaryMessage, pkt.Payload); err != nil {
				cancel()
				return
			}
		}
	})

	var (
		iceTimerMu       sync.Mutex
		disconnectTimer  *time.Timer
	)
	stopDisconnectTimer := func() {
		iceTimerMu.Lock()
		if disconnectTimer != nil {
			disconnectTimer.Stop()
			disconnectTimer = nil
		}
		iceTimerMu.Unlock()
	}
	defer stopDisconnectTimer()

	pc.OnICEConnectionStateChange(func(state webrtc.ICEConnectionState) {
		switch state {
		case webrtc.ICEConnectionStateConnected, webrtc.ICEConnectionStateCompleted:
			stopDisconnectTimer()
		case webrtc.ICEConnectionStateDisconnected:
			if ctx.Err() != nil {
				return
			}
			notice, _ := json.Marshal(map[string]any{
				"_bridge": "ice_state",
				"state":   "disconnected",
			})
			_ = sendWS(websocket.TextMessage, notice)
			iceTimerMu.Lock()
			if disconnectTimer == nil {
				disconnectTimer = time.AfterFunc(aiWebRTCDisconnectGrace, func() {
					if ctx.Err() == nil {
						sendBridgeError("WebRTC UDP 连接已中断（disconnected 超时）")
						cancel()
					}
				})
			}
			iceTimerMu.Unlock()
		case webrtc.ICEConnectionStateFailed, webrtc.ICEConnectionStateClosed:
			stopDisconnectTimer()
			if ctx.Err() == nil {
				sendBridgeError("WebRTC UDP 连接已断开（" + state.String() + "）")
				cancel()
			}
		}
	})

	offer, err := pc.CreateOffer(nil)
	if err != nil {
		sendBridgeError("生成 SDP Offer 失败：" + err.Error())
		return
	}
	gatherDone := webrtc.GatheringCompletePromise(pc)
	if err := pc.SetLocalDescription(offer); err != nil {
		sendBridgeError("设置本地 SDP 失败：" + err.Error())
		return
	}
	select {
	case <-gatherDone:
	case <-time.After(6 * time.Second):
	case <-ctx.Done():
		return
	}

	localSDP := pc.LocalDescription().SDP
	answerSDP, err := exchangeOpenAIWebRTCSDP(ctx, base, cfg.APIKey, cfg.Mode, localSDP, cfg.Session)
	if err != nil {
		if ctx.Err() == nil {
			log.Printf("ai webrtc exchange failed (%s): %v", cfg.Mode, err)
			sendBridgeError(err.Error())
		}
		return
	}

	if err := pc.SetRemoteDescription(webrtc.SessionDescription{
		Type: webrtc.SDPTypeAnswer,
		SDP:  answerSDP,
	}); err != nil {
		sendBridgeError("应用远端 SDP Answer 失败：" + err.Error())
		return
	}

	<-ctx.Done()
}

func exchangeOpenAIWebRTCSDP(ctx context.Context, base, apiKey, mode, offerSDP string, session json.RawMessage) (string, error) {
	client := newSSRFProtectedHTTPClient(15 * time.Second)
	return exchangeOpenAIWebRTCSDPWithClient(ctx, client, base, apiKey, mode, offerSDP, session)
}

func exchangeOpenAIWebRTCSDPWithClient(ctx context.Context, client *http.Client, base, apiKey, mode, offerSDP string, session json.RawMessage) (string, error) {
	if mode == "translation" {
		// Step 1: obtain short-lived ephemeral token for /v1/realtime/translations/calls.
		tokenBody, err := json.Marshal(map[string]any{"session": json.RawMessage(session)})
		if err != nil {
			return "", fmt.Errorf("编码同传会话失败：%w", err)
		}
		req1, err := http.NewRequestWithContext(ctx, "POST", base+"/v1/realtime/translations/client_secrets", bytes.NewReader(tokenBody))
		if err != nil {
			return "", err
		}
		req1.Header.Set("Authorization", "Bearer "+apiKey)
		req1.Header.Set("Content-Type", "application/json")
		resp1, err := client.Do(req1)
		if err != nil {
			return "", fmt.Errorf("申请同传令牌失败：%w", err)
		}
		raw1, rerr1 := readBoundedBody(resp1.Body, aiWebRTCMaxRespBytes)
		resp1.Body.Close()
		if rerr1 != nil {
			return "", fmt.Errorf("读取同传令牌响应失败：%w", rerr1)
		}
		if resp1.StatusCode >= 300 {
			return "", fmt.Errorf("同传令牌被拒 (%d)：%s", resp1.StatusCode, strings.TrimSpace(string(raw1)))
		}
		var tok struct {
			Value string `json:"value"`
		}
		if err := json.Unmarshal(raw1, &tok); err != nil || tok.Value == "" {
			return "", fmt.Errorf("同传令牌响应缺少 value")
		}

		// Step 2: exchange SDP directly with /v1/realtime/translations/calls.
		req2, err := http.NewRequestWithContext(ctx, "POST", base+"/v1/realtime/translations/calls", strings.NewReader(offerSDP))
		if err != nil {
			return "", err
		}
		req2.Header.Set("Authorization", "Bearer "+tok.Value)
		req2.Header.Set("Content-Type", "application/sdp")
		resp2, err := client.Do(req2)
		if err != nil {
			return "", fmt.Errorf("同传 WebRTC 握手失败：%w", err)
		}
		raw2, rerr2 := readBoundedBody(resp2.Body, aiWebRTCMaxRespBytes)
		resp2.Body.Close()
		if rerr2 != nil {
			return "", fmt.Errorf("读取同传 WebRTC 握手响应失败：%w", rerr2)
		}
		if resp2.StatusCode >= 300 {
			return "", fmt.Errorf("同传 WebRTC 握手被拒 (%d)：%s", resp2.StatusCode, strings.TrimSpace(string(raw2)))
		}
		return string(raw2), nil
	}

	// Unified interface for Realtime voice sessions: multipart form (sdp + session).
	var body bytes.Buffer
	mw := multipart.NewWriter(&body)
	if err := mw.WriteField("sdp", offerSDP); err != nil {
		return "", err
	}
	if len(session) > 0 {
		if err := mw.WriteField("session", string(session)); err != nil {
			return "", err
		}
	}
	if err := mw.Close(); err != nil {
		return "", err
	}

	req, err := http.NewRequestWithContext(ctx, "POST", base+"/v1/realtime/calls", &body)
	if err != nil {
		return "", err
	}
	req.Header.Set("Authorization", "Bearer "+apiKey)
	req.Header.Set("Content-Type", mw.FormDataContentType())
	resp, err := client.Do(req)
	if err != nil {
		return "", fmt.Errorf("WebRTC 握手失败：%w", err)
	}
	raw, rerr := readBoundedBody(resp.Body, aiWebRTCMaxRespBytes)
	resp.Body.Close()
	if rerr != nil {
		return "", fmt.Errorf("读取 WebRTC 握手响应失败：%w", rerr)
	}
	if resp.StatusCode >= 300 {
		return "", fmt.Errorf("WebRTC 握手被拒 (%d)：%s", resp.StatusCode, strings.TrimSpace(string(raw)))
	}
	return string(raw), nil
}
