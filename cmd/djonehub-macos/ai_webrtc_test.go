package main

import (
	"bytes"
	"context"
	"encoding/json"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func TestAIWebRTCCheckOrigin(t *testing.T) {
	cases := []struct {
		name      string
		host      string
		origin    string
		fetchSite string
		want      bool
	}{
		{"native_no_origin", "127.0.0.1:7575", "", "", true},
		{"same_host_http", "127.0.0.1:7575", "http://127.0.0.1:7575", "same-origin", true},
		{"same_host_https", "127.0.0.1:7575", "https://127.0.0.1:7575", "same-origin", true},
		{"cross_origin_domain", "127.0.0.1:7575", "https://evil.example", "cross-site", false},
		{"different_local_port", "127.0.0.1:7575", "http://127.0.0.1:3000", "same-site", false},
		{"localhost_mismatch", "127.0.0.1:7575", "http://localhost:7575", "same-site", false},
		{"cross_site_header_no_origin", "127.0.0.1:7575", "", "cross-site", false},
		{"invalid_scheme", "127.0.0.1:7575", "file://127.0.0.1:7575", "", false},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			req := httptest.NewRequest(http.MethodGet, "http://"+tc.host+"/api/ai/webrtc", nil)
			req.Host = tc.host
			if tc.origin != "" {
				req.Header.Set("Origin", tc.origin)
			}
			if tc.fetchSite != "" {
				req.Header.Set("Sec-Fetch-Site", tc.fetchSite)
			}
			if got := checkAIWebRTCOrigin(req); got != tc.want {
				t.Fatalf("checkAIWebRTCOrigin(%+v) = %v, want %v", tc, got, tc.want)
			}
		})
	}
}

func TestAIWebRTCValidateBaseURL(t *testing.T) {
	origLookup := aiWebRTCLookupIPAddr
	defer func() { aiWebRTCLookupIPAddr = origLookup }()

	aiWebRTCLookupIPAddr = func(_ context.Context, host string) ([]net.IPAddr, error) {
		switch host {
		case "api.openai.com", "generativelanguage.googleapis.com", "proxy.example.com":
			return []net.IPAddr{{IP: net.ParseIP("104.18.7.192")}}, nil
		case "rebind.example.com":
			return []net.IPAddr{{IP: net.ParseIP("104.18.7.192")}, {IP: net.ParseIP("127.0.0.1")}}, nil
		case "internal.example.com":
			return []net.IPAddr{{IP: net.ParseIP("10.0.0.5")}}, nil
		default:
			return nil, &net.DNSError{Err: "no such host", Name: host}
		}
	}

	ctx := context.Background()

	// Valid cases.
	got, err := validateAIWebRTCBaseURL(ctx, "")
	if err != nil || got != "https://api.openai.com" {
		t.Fatalf("empty base_url => (%q, %v), want https://api.openai.com", got, err)
	}
	got, err = validateAIWebRTCBaseURL(ctx, "https://api.openai.com/v1/")
	if err != nil || got != "https://api.openai.com" {
		t.Fatalf("/v1 normalization => (%q, %v)", got, err)
	}
	got, err = validateAIWebRTCBaseURL(ctx, "https://proxy.example.com")
	if err != nil || got != "https://proxy.example.com" {
		t.Fatalf("public proxy => (%q, %v)", got, err)
	}

	// Blocked SSRF / invalid cases.
	blocked := []string{
		"http://api.openai.com",
		"http://127.0.0.1:7575",
		"https://127.0.0.1",
		"https://[::1]",
		"https://169.254.169.254",
		"https://10.0.0.1",
		"https://172.16.0.1",
		"https://192.168.1.1",
		"https://100.64.0.1",
		"https://localhost",
		"https://foo.local",
		"https://metadata.google.internal",
		"https://rebind.example.com",
		"https://internal.example.com",
		"https://user:pass@api.openai.com",
		"https://api.openai.com?foo=bar",
		"ftp://api.openai.com",
	}
	for _, raw := range blocked {
		if u, err := validateAIWebRTCBaseURL(ctx, raw); err == nil {
			t.Errorf("expected base_url %q to be rejected, but got %q", raw, u)
		}
	}
}

func TestAIWebRTCReadBoundedBody(t *testing.T) {
	small := bytes.Repeat([]byte("a"), 1024)
	got, err := readBoundedBody(bytes.NewReader(small), 2048)
	if err != nil || len(got) != 1024 {
		t.Fatalf("small body => len=%d err=%v", len(got), err)
	}
	big := bytes.Repeat([]byte("b"), 2049)
	if _, err := readBoundedBody(bytes.NewReader(big), 2048); err == nil {
		t.Fatalf("expected oversized body to fail")
	}
}

func TestAIWebRTCSTUNServersConfigured(t *testing.T) {
	if len(aiWebRTCSTUNServers) == 0 || len(aiWebRTCSTUNServers[0].URLs) < 2 {
		t.Fatalf("expected STUN servers configured, got %+v", aiWebRTCSTUNServers)
	}
}

func TestAIWebRTCBridgeRejectsCrossOriginAndSSRF(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(aiWebRTCBridgeAPI))
	defer srv.Close()
	wsURL := "ws" + strings.TrimPrefix(srv.URL, "http")

	// Cross-origin upgrade must fail with HTTP 403.
	h := http.Header{}
	h.Set("Origin", "https://evil.example")
	_, resp, err := websocket.DefaultDialer.Dial(wsURL, h)
	if err == nil {
		t.Fatalf("expected cross-origin WebSocket upgrade to fail")
	}
	if resp != nil && resp.StatusCode != http.StatusForbidden {
		t.Fatalf("expected 403 for cross-origin upgrade, got %d", resp.StatusCode)
	}

	// Native upgrade (no Origin) with SSRF base_url must receive _bridge:error.
	conn, _, err := websocket.DefaultDialer.Dial(wsURL, nil)
	if err != nil {
		t.Fatalf("dial failed: %v", err)
	}
	defer conn.Close()

	initPayload, _ := json.Marshal(aiWebRTCInit{
		Mode:    "realtime",
		BaseURL: "https://169.254.169.254",
		APIKey:  "sk-test",
	})
	if err := conn.WriteMessage(websocket.TextMessage, initPayload); err != nil {
		t.Fatalf("write init failed: %v", err)
	}
	_ = conn.SetReadDeadline(time.Now().Add(3 * time.Second))
	_, msg, err := conn.ReadMessage()
	if err != nil {
		t.Fatalf("expected bridge error frame, got err=%v", err)
	}
	var env map[string]any
	if err := json.Unmarshal(msg, &env); err != nil {
		t.Fatalf("unmarshal bridge frame: %v", err)
	}
	if env["_bridge"] != "error" {
		t.Fatalf("expected _bridge=error for SSRF base_url, got %v", env)
	}
}

func TestAIWebRTCWSCloseCancelsUpstreamHandshake(t *testing.T) {
	origLookup := aiWebRTCLookupIPAddr
	defer func() { aiWebRTCLookupIPAddr = origLookup }()

	lookupStarted := make(chan struct{}, 1)
	lookupCanceled := make(chan struct{}, 1)
	aiWebRTCLookupIPAddr = func(ctx context.Context, _ string) ([]net.IPAddr, error) {
		select {
		case lookupStarted <- struct{}{}:
		default:
		}
		<-ctx.Done()
		select {
		case lookupCanceled <- struct{}{}:
		default:
		}
		return nil, ctx.Err()
	}

	srv := httptest.NewServer(http.HandlerFunc(aiWebRTCBridgeAPI))
	defer srv.Close()
	wsURL := "ws" + strings.TrimPrefix(srv.URL, "http")

	conn, _, err := websocket.DefaultDialer.Dial(wsURL, nil)
	if err != nil {
		t.Fatalf("dial failed: %v", err)
	}

	initPayload, _ := json.Marshal(aiWebRTCInit{
		Mode:    "realtime",
		BaseURL: "https://api.openai.com",
		APIKey:  "sk-test",
	})
	if err := conn.WriteMessage(websocket.TextMessage, initPayload); err != nil {
		t.Fatalf("write init failed: %v", err)
	}

	select {
	case <-lookupStarted:
	case <-time.After(2 * time.Second):
		t.Fatalf("lookup never started")
	}

	// Closing the client WebSocket must cancel the upstream context promptly.
	_ = conn.Close()

	select {
	case <-lookupCanceled:
	case <-time.After(1 * time.Second):
		t.Fatalf("closing WS did not cancel upstream handshake context promptly")
	}
}
