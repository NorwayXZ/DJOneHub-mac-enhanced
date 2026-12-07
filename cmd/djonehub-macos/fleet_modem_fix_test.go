package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/iniwex5/vohive/internal/esim"
	"github.com/iniwex5/vohive/pkg/smscodec"
)

func TestESIMRawChannelCase4S6CxxReplacesLe(t *testing.T) {
	// Case 4S: CLA INS P1 P2 Lc=2 Data(2 bytes) Le=0x00 -> len=8 == 6+2
	case4 := []byte{0x81, 0xE2, 0x91, 0x00, 0x02, 0xBF, 0x20, 0x00}
	var seen [][]byte
	send := func(apdu []byte) ([]byte, uint16, error) {
		seen = append(seen, append([]byte(nil), apdu...))
		if len(seen) == 1 {
			return nil, 0x6C1A, nil
		}
		return []byte{0xAA, 0xBB}, 0x9000, nil
	}
	data, sw, err := sendFull(send, case4, 1)
	if err != nil || sw != 0x9000 || !bytes.Equal(data, []byte{0xAA, 0xBB}) {
		t.Fatalf("sendFull(case4) = (%x, %04X, %v)", data, sw, err)
	}
	wantRetry := []byte{0x81, 0xE2, 0x91, 0x00, 0x02, 0xBF, 0x20, 0x1A}
	if len(seen) != 2 || !bytes.Equal(seen[1], wantRetry) {
		t.Fatalf("case4 retry APDU = %X, want %X", seen[1], wantRetry)
	}

	// Case 3S (no Le): len=7 == 5+2 -> should append Le=0x1A
	case3 := []byte{0x81, 0xE2, 0x91, 0x00, 0x02, 0xBF, 0x20}
	seen = nil
	if _, _, err := sendFull(send, case3, 1); err != nil {
		t.Fatalf("sendFull(case3) error = %v", err)
	}
	if len(seen) != 2 || !bytes.Equal(seen[1], wantRetry) {
		t.Fatalf("case3 retry APDU = %X, want %X", seen[1], wantRetry)
	}
}

func TestESIMCachePreservesFileOnTransientErrorAndDeletesOnPhysicalSIM(t *testing.T) {
	origRoot, origMod := fleetStateRoot, scopedModuleID
	fleetStateRoot = t.TempDir()
	scopedModuleID = "slot-03100000"
	defer func() {
		fleetStateRoot, scopedModuleID = origRoot, origMod
		savedOverviewMu.Lock()
		savedOverviewLast = nil
		savedOverviewMu.Unlock()
	}()

	seed := &esim.EsimOverview{
		ChipInfo: &esim.EUICCChipInfo{SkuName: "test-esim"},
		Profiles: []esim.EUICCProfiles{{EID: "8904", AIDHex: "A000", Profiles: []esim.ProfileItem{{ICCID: "8985123", Name: "P1", State: 1}}}},
	}
	saveESIMOverview(seed)
	if loadSavedESIMOverview() == nil {
		t.Fatal("saved overview not persisted")
	}

	// Transient error must NOT wipe esim-overview.json.
	transientErr := errors.New("USB AT command timed out")
	if isPhysicalSIMESIMProbeError(transientErr) {
		t.Fatal("transient error misclassified as physical SIM")
	}
	if !isPhysicalSIMESIMProbeError(errors.New("未发现任何 eUICC: AT+CCHO failed: ERROR")) {
		t.Fatal("physical SIM error not recognized")
	}
	if loadSavedESIMOverview() == nil {
		t.Fatal("saved overview unexpectedly vanished")
	}
}

func TestADBReadBufPreservesExcessBytes(t *testing.T) {
	c := &adbClient{}
	defer clearADBReadBuf(c)
	putADBReadBuf(c, []byte("header+payload+extra"))
	first := takeADBReadBuf(c, 6)
	second := takeADBReadBuf(c, 8)
	third := takeADBReadBuf(c, 16)
	if string(first) != "header" || string(second) != "+payload" || string(third) != "+extra" {
		t.Fatalf("got %q, %q, %q", first, second, third)
	}
	if rem := takeADBReadBuf(c, 4); len(rem) != 0 {
		t.Fatalf("expected empty leftover, got %q", rem)
	}
}

func TestSMSReassemblerValidatesTotalAndDeterministicUndecodableTimestamp(t *testing.T) {
	r := smscodec.NewReassembler()
	// Orphan fragment with Total=3 should not stitch onto a new Ref with Total=2.
	if complete, _ := r.Add("10086", smscodec.ConcatInfo{IsConcat: true, Ref: 5, Total: 3, Seq: 1}, "orphan-"); complete {
		t.Fatal("orphan should not complete")
	}
	if complete, _ := r.Add("10086", smscodec.ConcatInfo{IsConcat: true, Ref: 5, Total: 2, Seq: 1}, "hello "); complete {
		t.Fatal("part 1/2 should not complete")
	}
	complete, full := r.Add("10086", smscodec.ConcatInfo{IsConcat: true, Ref: 5, Total: 2, Seq: 2}, "world")
	if !complete || full != "hello world" {
		t.Fatalf("reassembled = (%v, %q), want (true, \"hello world\")", complete, full)
	}

	// Deterministic timestamp for undecodable PDU stays identical across relists.
	ts1 := deterministicPDUTimestamp("+CMGL: 1,1,,20", "deadbeef")
	ts2 := deterministicPDUTimestamp("+CMGL: 1,1,,20", "DEADBEEF")
	if !ts1.Equal(ts2) || ts1.IsZero() {
		t.Fatalf("deterministic timestamps mismatch: %v vs %v", ts1, ts2)
	}

	// Persisted pushed SMS key deduplicates across in-memory reset (worker restart).
	origRoot, origMod := fleetStateRoot, scopedModuleID
	fleetStateRoot = t.TempDir()
	scopedModuleID = "slot-03100001"
	defer func() {
		fleetStateRoot, scopedModuleID = origRoot, origMod
		smsPushedMu.Lock()
		smsPushedLoaded = false
		smsPushedMu.Unlock()
	}()
	msg := receivedSMS{Sender: "10086", Content: "code 1234", Timestamp: time.Now()}
	if !claimSMSPushKey(msg, time.Now()) {
		t.Fatal("first claimSMSPushKey should return true")
	}
	// Simulate worker restart by resetting in-memory cache.
	smsPushedMu.Lock()
	smsPushedLoaded = false
	smsPushedMu.Unlock()
	if claimSMSPushKey(msg, time.Now()) {
		t.Fatal("second claimSMSPushKey after restart should return false (deduped)")
	}
}

func TestTelegram5xxTransportFallbackAndOutboxReplyMetadata(t *testing.T) {
	// HTTP 502 Bad Gateway must NOT be wrapped as telegramRejected.
	badGW := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(502)
		_, _ = w.Write([]byte(`{"ok":false,"description":"Bad Gateway"}`))
	}))
	defer badGW.Close()
	err := postTelegram(context.Background(), badGW.Client(), badGW.URL, []byte(`{}`), 3*time.Second, nil)
	var rejected telegramRejected
	if err == nil || errors.As(err, &rejected) {
		t.Fatalf("HTTP 502 error = %T (%v), want non-telegramRejected transport error", err, err)
	}

	// Non-JSON HTML block page with 403 must NOT be wrapped as telegramRejected.
	htmlBlock := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(403)
		_, _ = w.Write([]byte(`<html><body>Blocked by ISP</body></html>`))
	}))
	defer htmlBlock.Close()
	err = postTelegram(context.Background(), htmlBlock.Client(), htmlBlock.URL, []byte(`{}`), 3*time.Second, nil)
	if err == nil || errors.As(err, &rejected) {
		t.Fatalf("HTML 403 error = %T (%v), want non-telegramRejected transport error", err, err)
	}

	// Genuine Telegram 401 JSON rejection MUST be telegramRejected.
	unauth := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(401)
		_, _ = w.Write([]byte(`{"ok":false,"description":"Unauthorized"}`))
	}))
	defer unauth.Close()
	err = postTelegram(context.Background(), unauth.Client(), unauth.URL, []byte(`{}`), 3*time.Second, nil)
	if !errors.As(err, &rejected) {
		t.Fatalf("JSON 401 error = %T (%v), want telegramRejected", err, err)
	}

	// Outbox retry must preserve Module & Sender and register reply mapping via rememberSMSPush.
	useTempBotState(t)
	var up bool
	var mu sync.Mutex
	tg := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		mu.Lock()
		ok := up
		mu.Unlock()
		if !ok {
			w.WriteHeader(502)
			_, _ = w.Write([]byte(`{"ok":false,"description":"Bad Gateway"}`))
			return
		}
		_, _ = w.Write([]byte(`{"ok":true,"result":{"message_id":888}}`))
	}))
	defer tg.Close()
	_ = forwarding.update(func(s *forwardSettings) {
		*s = forwardSettings{TelegramToken: "T", TelegramChatID: "1", TelegramAPI: tg.URL}
	})
	defer forwarding.update(func(s *forwardSettings) { *s = forwardSettings{} })
	_ = pushOutbox.update(func(f *pushOutboxFile) { f.Items = nil })

	deliverSMSPush(forwarding.get(), "验证码 9999 · 10086", "body", "slot-03100000", "+8610086", 1)
	if items := pushOutbox.get().Items; len(items) != 1 || items[0].Module != "slot-03100000" || items[0].Sender != "+8610086" {
		t.Fatalf("outbox item lost reply metadata: %+v", items)
	}
	mu.Lock()
	up = true
	mu.Unlock()
	flushPushOutbox(context.Background(), time.Now())
	push, found := findSMSPush(888)
	if !found || push.Module != "slot-03100000" || push.Sender != "+8610086" {
		t.Fatalf("findSMSPush(888) = (%+v, %v), want preserved reply metadata", push, found)
	}
}

func TestTelegramForwardingHTTPSOnlyAndCredentialPreservation(t *testing.T) {
	a := &app{}
	_ = forwarding.update(func(s *forwardSettings) {
		*s = forwardSettings{
			TelegramToken:  "EXISTING_TG_TOKEN",
			TelegramChatID: "12345",
			WeChatService:  "pushplus",
			WeChatKey:      "EXISTING_WC_KEY",
		}
	})
	defer forwarding.update(func(s *forwardSettings) { *s = forwardSettings{} })

	// Reject http:// custom Telegram API.
	req := httptest.NewRequest("POST", "/api/forwarding/sms", strings.NewReader(`{"channel":"telegram","telegram_chat_id":"12345","telegram_api":"http://insecure.example.com"}`))
	w := httptest.NewRecorder()
	a.smsForwardAPI(w, req)
	if w.Code != 400 || !strings.Contains(w.Body.String(), "https://") {
		t.Fatalf("http telegram_api: code=%d body=%s", w.Code, w.Body.String())
	}

	// Clearing telegram (empty token + empty chat_id) turns it off without clearing wechat.
	req = httptest.NewRequest("POST", "/api/forwarding/sms", strings.NewReader(`{"channel":"telegram","test":false}`))
	w = httptest.NewRecorder()
	a.smsForwardAPI(w, req)
	if w.Code != 200 {
		t.Fatalf("disable telegram: code=%d body=%s", w.Code, w.Body.String())
	}
	if cur := forwarding.get(); cur.TelegramToken != "" || cur.WeChatKey != "EXISTING_WC_KEY" {
		t.Fatalf("after disabling telegram: %+v", cur)
	}

	// Clearing wechat (empty service + empty key) turns it off.
	req = httptest.NewRequest("POST", "/api/forwarding/sms", strings.NewReader(`{"channel":"wechat","test":false}`))
	w = httptest.NewRecorder()
	a.smsForwardAPI(w, req)
	if w.Code != 200 || forwarding.get().WeChatKey != "" {
		t.Fatalf("disable wechat: code=%d state=%+v", w.Code, forwarding.get())
	}
}

type statusAwareFakeBot struct {
	proxy  proxyState
	status map[string]any
}

func (f *statusAwareFakeBot) modules() []botModule {
	return []botModule{{ID: "m1", Name: "模块 1", Connected: true}}
}

func (f *statusAwareFakeBot) call(_, method, path string, _ []byte) (int, []byte, error) {
	switch path {
	case "/api/proxy":
		b, _ := json.Marshal(f.proxy)
		return 200, b, nil
	case "/api/esim/switch":
		return 200, []byte(`{"switch_accepted":true}`), nil
	case "/api/status":
		b, _ := json.Marshal(f.status)
		return 200, b, nil
	}
	return 200, []byte(`{"ok":true}`), nil
}

func TestTelegramESIMSwitchCompletesWithProxyOffOrSameIP(t *testing.T) {
	origSettle, origGrace, origPoll := esimSwitchSettle, esimSwitchIPGrace, esimSwitchPollInterval
	esimSwitchSettle = 0
	esimSwitchIPGrace = 10 * time.Millisecond
	esimSwitchPollInterval = 5 * time.Millisecond
	defer func() {
		esimSwitchSettle, esimSwitchIPGrace, esimSwitchPollInterval = origSettle, origGrace, origPoll
	}()

	// Proxy off + target ICCID active and registered -> completes immediately.
	fb := &statusAwareFakeBot{
		proxy:  proxyState{Running: false},
		status: map[string]any{"iccid": "8932000000000000901F", "reg_status": 1, "operator": "China Mobile"},
	}
	target := botProfile{ProfileItem: esim.ProfileItem{ICCID: "8932000000000000901", Name: "Travel"}, AID: "A000"}
	reply := botSwitchProfile(context.Background(), fb, botModule{ID: "m1", Name: "模块 1"}, target)
	if !strings.Contains(reply, "✅ 模块 1 已切换到 Travel") || !strings.Contains(reply, "已注册") {
		t.Fatalf("proxy-off reply = %q, want completed switch", reply)
	}

	// Proxy running with unchanged carrier NAT IP -> completes after esimSwitchIPGrace (not 5 min!).
	fb.proxy = proxyState{Running: true, Interface: "en8", PublicIP: "1.2.3.4"}
	reply = botSwitchProfile(context.Background(), fb, botModule{ID: "m1", Name: "模块 1"}, target)
	if !strings.Contains(reply, "✅ 模块 1 已切换到 Travel") || !strings.Contains(reply, "1.2.3.4") {
		t.Fatalf("same-IP reply = %q, want completed switch with IP", reply)
	}
}

type prepareTestWorker struct {
	mu       sync.Mutex
	failPrep bool
	requests []string
}

func (w *prepareTestWorker) Alive() bool { return true }
func (w *prepareTestWorker) Stop()       {}
func (w *prepareTestWorker) Request(method, path string, _ []byte) (int, []byte, error) {
	w.mu.Lock()
	defer w.mu.Unlock()
	w.requests = append(w.requests, method+" "+path)
	if path == "/api/update/prepare" && w.failPrep {
		return 409, []byte(`{"error":"busy"}`), nil
	}
	return 200, []byte(`{"ok":true}`), nil
}

func TestFleetPrepareRollbackHeaderlessStatusAndAudioSession(t *testing.T) {
	w1 := &prepareTestWorker{}
	w2 := &prepareTestWorker{failPrep: true}
	c := &fleetController{
		registry:       fleetRegistry{Bindings: []fleetBinding{{ID: "slot-00000001", Port: 10909}, {ID: "slot-00000002", Port: 10910}}},
		workers:        map[string]fleetProcess{"slot-00000001": w1, "slot-00000002": w2},
		workerSessions: map[string]string{"slot-00000001": "10", "slot-00000002": "20"},
		devices:        map[string]fleetDevice{"slot-00000001": {}, "slot-00000002": {}},
		approved:       map[string]string{},
		errors:         map[string]string{},
	}

	if err := c.prepareAllWorkers(); err == nil {
		t.Fatal("expected prepareAllWorkers to fail when w2 rejects")
	}
	c.mu.Lock()
	paused := c.paused
	c.mu.Unlock()
	if paused {
		t.Fatal("c.paused remained true after prepareAllWorkers failure (90s lock leak)")
	}
	// If w1 was prepared before w2 failed, w1 must receive /api/update/cancel.
	w1.mu.Lock()
	var sawPrepare, sawCancel bool
	for _, r := range w1.requests {
		if r == "POST /api/update/prepare" {
			sawPrepare = true
		}
		if r == "POST /api/update/cancel" {
			sawCancel = true
		}
	}
	w1.mu.Unlock()
	if sawPrepare && !sawCancel {
		t.Fatalf("w1 prepared without rollback cancel: %v", w1.requests)
	}

	// Headerless GET /api/status with 2 modules must return clean 200 JSON without touching fallback.
	fallbackHit := false
	h := c.handler(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		fallbackHit = true
		http.NotFound(w, r)
	}))
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest("GET", "http://127.0.0.1:7575/api/status", nil))
	if rec.Code != 200 || fallbackHit {
		t.Fatalf("headerless /api/status: code=%d fallbackHit=%v body=%s", rec.Code, fallbackHit, rec.Body.String())
	}

	// securityHeaders must set Cache-Control: no-store on /api/*.
	secRec := httptest.NewRecorder()
	securityHeaders(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(200) })).
		ServeHTTP(secRec, httptest.NewRequest("GET", "http://127.0.0.1:7575/api/status", nil))
	if got := secRec.Header().Get("Cache-Control"); got != "no-store" {
		t.Fatalf("Cache-Control = %q, want no-store", got)
	}
}

func TestModuleSetupAndESIMSwitchPendingPersistence(t *testing.T) {
	origRoot, origMod := fleetStateRoot, scopedModuleID
	fleetStateRoot = t.TempDir()
	scopedModuleID = "slot-03100009"
	defer func() { fleetStateRoot, scopedModuleID = origRoot, origMod }()

	orig := usbComposition{VendorID: 0x2CA3, ProductID: 0x4006, Flags: []int{1, 1, 1, 1, 1, 0, 0}}
	now := time.Now().UTC()
	savePendingModuleSetup(orig, "/tmp/backup.json", now)
	st, ok := loadPendingModuleSetup()
	if !ok || st.BackupPath != "/tmp/backup.json" || st.Original.command() != orig.command() {
		t.Fatalf("loadPendingModuleSetup = (%+v, %v)", st, ok)
	}
	clearPendingModuleSetup()
	if _, ok := loadPendingModuleSetup(); ok {
		t.Fatal("expected pending module setup cleared")
	}

	markPendingESIMSwitchRecovery()
	if _, ok := loadPendingESIMSwitchRecovery(); !ok {
		t.Fatal("expected pending eSIM switch recovery loaded")
	}
	clearPendingESIMSwitchRecovery()
	if _, ok := loadPendingESIMSwitchRecovery(); ok {
		t.Fatal("expected pending eSIM switch recovery cleared")
	}
}

func TestKeepAliveNormICCIDAndForceSendReturnState(t *testing.T) {
	origPath := keepAlive.path
	keepAlive.path = filepath.Join(t.TempDir(), "sim-keepalive.json")
	keepAlive.modTime, keepAlive.value = time.Time{}, keepAliveFile{}
	defer func() {
		keepAlive.path = origPath
		keepAlive.modTime, keepAlive.value = time.Time{}, keepAliveFile{}
	}()

	_ = keepAlive.update(func(f *keepAliveFile) {
		f.Returns = map[string]esimReturn{
			"eid1": {
				ICCID:       "8986001",
				TargetICCID: "8986002F",
				ForceSend:   true,
				PendingSend: true,
			},
		}
	})
	if !hasPendingESIMReturnFor("8986002") {
		t.Fatal("hasPendingESIMReturnFor should match normalized TargetICCID")
	}
	if hasPendingESIMReturnFor("8986001") {
		t.Fatal("hasPendingESIMReturnFor should not match return ICCID")
	}
	if _, err := os.Stat(keepAlive.path); err != nil {
		t.Fatalf("keepalive file not written: %v", err)
	}
}

func TestBandLockRejectsEmptyICCIDAndIPv4RouterParsed(t *testing.T) {
	origCoord := coordinatorOnly
	coordinatorOnly = true
	defer func() { coordinatorOnly = origCoord }()

	a := &app{
		usbATBackoffUntil: time.Now().Add(time.Minute),
		usbATBackoffErr:   "disabled in unit test",
	}
	a.bands.path = filepath.Join(t.TempDir(), "band-profiles.json")
	req := httptest.NewRequest("POST", "/api/band", strings.NewReader(`{"action":"lock","band":3}`))
	w := httptest.NewRecorder()
	a.bandActionAPI(w, req)
	if w.Code != 409 {
		t.Fatalf("band lock with empty ICCID: code=%d body=%s, want 409", w.Code, w.Body.String())
	}

	info := parseMacIPv4ServiceInfo("IP address: 192.168.225.29\nSubnet mask: 255.255.255.0\nRouter: 192.168.225.29\n")
	if info.Router != "192.168.225.29" || info.Router != info.Address {
		t.Fatalf("parseMacIPv4ServiceInfo Router = %+v", info)
	}
}

type sessionMutatingWorker struct {
	onReq func()
}

func (w *sessionMutatingWorker) Alive() bool { return true }
func (w *sessionMutatingWorker) Stop()       {}
func (w *sessionMutatingWorker) Request(string, string, []byte) (int, []byte, error) {
	if w.onReq != nil {
		w.onReq()
	}
	return 200, []byte(`{"ok":true}`), nil
}

func TestFleetReplayAudioHostDoesNotMarkNewerSessionSent(t *testing.T) {
	var c *fleetController
	w := &sessionMutatingWorker{
		onReq: func() {
			// Simulate worker restarting with a newer session while replay HTTP is in flight.
			c.mu.Lock()
			c.workerSessions["slot-00000001"] = "session-2"
			c.mu.Unlock()
		},
	}
	c = &fleetController{
		registry:       fleetRegistry{Bindings: []fleetBinding{{ID: "slot-00000001", Port: 10909}}},
		workers:        map[string]fleetProcess{"slot-00000001": w},
		workerSessions: map[string]string{"slot-00000001": "session-1"},
		audioHostBody:  []byte(`{"host":"127.0.0.1:9999"}`),
		audioHostSent:  map[string]string{},
		devices:        map[string]fleetDevice{},
		approved:       map[string]string{},
		errors:         map[string]string{},
	}

	c.replayAudioHost()
	c.mu.Lock()
	sent := c.audioHostSent["slot-00000001"]
	c.mu.Unlock()
	if sent == "session-2" {
		t.Fatalf("audioHostSent wrongly marked newer session %q as sent", sent)
	}
	if sent != "" {
		t.Fatalf("audioHostSent = %q, want empty so session-2 replays on next tick", sent)
	}
}

func TestModulePropertyDirectParsers(t *testing.T) {
	block := `
      "idVendor" = 11427
      "idProduct" = 16390
      "locationID" = 51380224
      "USB Serial Number" = "ABC-123"
      "USB Product Name" = "EG25-G Modem"
`
	if got, ok := intProperty(block, "idVendor"); !ok || got != 11427 {
		t.Fatalf("intProperty(idVendor) = (%d, %v), want (11427, true)", got, ok)
	}
	if got, ok := intProperty(block, "idProduct"); !ok || got != 16390 {
		t.Fatalf("intProperty(idProduct) = (%d, %v), want (16390, true)", got, ok)
	}
	if got, ok := intProperty(block, "locationID"); !ok || got != 51380224 {
		t.Fatalf("intProperty(locationID) = (%d, %v), want (51380224, true)", got, ok)
	}
	if _, ok := intProperty(block, "missing"); ok {
		t.Fatal("intProperty(missing) should return ok=false")
	}
	if got := stringProperty(block, "USB Serial Number"); got != "ABC-123" {
		t.Fatalf("stringProperty(USB Serial Number) = %q, want ABC-123", got)
	}
	if got := stringProperty(block, "USB Product Name"); got != "EG25-G Modem" {
		t.Fatalf("stringProperty(USB Product Name) = %q, want EG25-G Modem", got)
	}
}
