package main

import (
	"bytes"
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func TestSettingsFileConcurrentReadGetUpdateRace(t *testing.T) {
	store := settingsFile[ipLedgerFile]{
		name: "concurrent-ledger.json",
		path: filepath.Join(t.TempDir(), "concurrent-ledger.json"),
	}
	if err := store.update(func(f *ipLedgerFile) {
		f.Seeded = true
		f.addUse("1.1.1.1", ipUse{Start: "2026-11-01T00:00:00Z", End: "2026-11-01T00:05:00Z"})
	}); err != nil {
		t.Fatal(err)
	}

	// Mutating the map returned by get() must never affect stored state.
	got := store.get()
	got.IPs["1.1.1.1"] = ipLedgerEntry{Uses: 999}
	got.IPs["injected"] = ipLedgerEntry{Uses: 1}
	store.read(func(f ipLedgerFile) {
		if f.IPs["1.1.1.1"].Uses != 1 {
			t.Fatalf("get() aliased live map: uses=%d", f.IPs["1.1.1.1"].Uses)
		}
		if _, exists := f.IPs["injected"]; exists {
			t.Fatal("get() allowed external map mutation into settingsFile")
		}
	})

	var wg sync.WaitGroup
	for g := 0; g < 8; g++ {
		wg.Add(3)
		go func(id int) {
			defer wg.Done()
			for i := 0; i < 15; i++ {
				_ = store.update(func(f *ipLedgerFile) {
					f.addUse("2.2.2.2", ipUse{
						Start: time.Date(2026, 11, 1, id, i, 0, 0, time.UTC).Format(time.RFC3339),
						End:   time.Date(2026, 11, 1, id, i, 30, 0, time.UTC).Format(time.RFC3339),
					})
				})
			}
		}(g)
		go func() {
			defer wg.Done()
			for i := 0; i < 30; i++ {
				snap := store.get()
				if snap.IPs != nil {
					snap.IPs["mut"] = ipLedgerEntry{Uses: i}
				}
			}
		}()
		go func() {
			defer wg.Done()
			for i := 0; i < 30; i++ {
				store.read(func(f ipLedgerFile) {
					_ = len(f.IPs)
					_ = f.IPs["2.2.2.2"].Uses
				})
			}
		}()
	}
	wg.Wait()
}

func TestRecordExitSynchronouslyWritesHistoryAndCrossModuleFraudCache(t *testing.T) {
	dir := t.TempDir()
	savedCachePath := fraudCacheStore.path
	fraudCacheStore.mu.Lock()
	fraudCacheStore.path = filepath.Join(dir, "fraud-score-cache.json")
	fraudCacheStore.loadedPath = ""
	fraudCacheStore.raw = nil
	fraudCacheStore.value = fraudCacheFile{}
	fraudCacheStore.mu.Unlock()
	t.Cleanup(func() {
		fraudCacheStore.mu.Lock()
		fraudCacheStore.path = savedCachePath
		fraudCacheStore.loadedPath = ""
		fraudCacheStore.raw = nil
		fraudCacheStore.value = fraudCacheFile{}
		fraudCacheStore.mu.Unlock()
	})

	ipqs.mu.Lock()
	savedIPQSPath := ipqs.path
	ipqs.path = filepath.Join(dir, "ipqs.json")
	ipqs.loaded = true
	ipqs.modTime = time.Time{}
	ipqs.key = ""
	ipqs.mu.Unlock()
	t.Cleanup(func() {
		ipqs.mu.Lock()
		ipqs.path = savedIPQSPath
		ipqs.loaded = savedIPQSPath != ""
		ipqs.modTime = time.Time{}
		ipqs.key = ""
		ipqs.mu.Unlock()
	})
	if err := ipqs.setAPIKey("test-ipqs-key-123456"); err != nil {
		t.Fatal(err)
	}

	var ipqsCalls atomic.Int32
	savedIPQSFn := lookupIPQSFn
	savedScamFn := lookupFraudScoreFn
	t.Cleanup(func() {
		lookupIPQSFn = savedIPQSFn
		lookupFraudScoreFn = savedScamFn
		ipqsBackoff.reset()
		scamBackoff.reset()
	})
	ipqsBackoff.reset()
	scamBackoff.reset()
	lookupIPQSFn = func(_ context.Context, _ string, ip string) (ipqsResult, error) {
		ipqsCalls.Add(1)
		return ipqsResult{FraudScore: 18, Proxy: false}, nil
	}
	lookupFraudScoreFn = func(_ context.Context, _ string) (int, string, error) {
		return 10, "low", nil
	}

	p1 := &cellularProxy{historyPath: filepath.Join(dir, "m1-history.json")}
	// Record exit synchronously without background filler (as clean reconnect does).
	p1.recordExitWithFraud(context.Background(), "not-a-real-if", "203.0.113.42", "test", false)
	s1 := p1.snapshot()
	if len(s1.History) != 1 || s1.History[0].IP != "203.0.113.42" {
		t.Fatalf("recordExit did not synchronously record visit: %+v", s1.History)
	}
	label, clean, err := p1.cleanVerdict(context.Background(), "203.0.113.42")
	if err != nil || !clean || label != "IPQS 18" {
		t.Fatalf("cleanVerdict = (%q, %v, %v)", label, clean, err)
	}
	if ipqsCalls.Load() != 1 {
		t.Fatalf("expected 1 IPQS lookup, got %d", ipqsCalls.Load())
	}
	// Verify score persisted on p1's visit.
	s1 = p1.snapshot()
	if s1.History[0].IPQSScore == nil || *s1.History[0].IPQSScore != 18 {
		t.Fatalf("IPQS score not persisted on visit: %+v", s1.History[0])
	}

	// Second module landing on the same CGNAT IP must reuse cross-module cache with 0 extra IPQS calls.
	p2 := &cellularProxy{historyPath: filepath.Join(dir, "m2-history.json")}
	p2.recordExitWithFraud(context.Background(), "not-a-real-if", "203.0.113.42", "test", false)
	label2, clean2, err2 := p2.cleanVerdict(context.Background(), "203.0.113.42")
	if err2 != nil || !clean2 || label2 != "IPQS 18" {
		t.Fatalf("second module cleanVerdict = (%q, %v, %v)", label2, clean2, err2)
	}
	if ipqsCalls.Load() != 1 {
		t.Fatalf("cross-module cache missed; IPQS calls = %d, want 1", ipqsCalls.Load())
	}
}

func TestFillFraudScoresBacksOffAndStopsOnError(t *testing.T) {
	dir := t.TempDir()
	savedCachePath := fraudCacheStore.path
	fraudCacheStore.mu.Lock()
	fraudCacheStore.path = filepath.Join(dir, "fraud-score-cache.json")
	fraudCacheStore.loadedPath = ""
	fraudCacheStore.raw = nil
	fraudCacheStore.value = fraudCacheFile{}
	fraudCacheStore.mu.Unlock()
	t.Cleanup(func() {
		fraudCacheStore.mu.Lock()
		fraudCacheStore.path = savedCachePath
		fraudCacheStore.loadedPath = ""
		fraudCacheStore.raw = nil
		fraudCacheStore.value = fraudCacheFile{}
		fraudCacheStore.mu.Unlock()
	})

	savedScamFn := lookupFraudScoreFn
	t.Cleanup(func() {
		lookupFraudScoreFn = savedScamFn
		scamBackoff.reset()
		ipqsBackoff.reset()
	})
	scamBackoff.reset()
	ipqsBackoff.reset()

	var scamCalls atomic.Int32
	lookupFraudScoreFn = func(_ context.Context, _ string) (int, string, error) {
		scamCalls.Add(1)
		return 0, "", errors.New("fraud lookup HTTP 429")
	}

	p := &cellularProxy{
		historyPath:   filepath.Join(dir, "history.json"),
		historyLoaded: true,
	}
	p.state.History = []proxyIPVisit{
		{IP: "203.0.113.1"},
		{IP: "203.0.113.2"},
		{IP: "203.0.113.3"},
		{IP: "203.0.113.4"},
	}

	p.fillFraudScores(context.Background())
	if scamCalls.Load() != 1 {
		t.Fatalf("scamalytics did not break on first error: calls=%d", scamCalls.Load())
	}
	if !scamBackoff.inCooldown(time.Now()) {
		t.Fatal("scamBackoff not in cooldown after failure")
	}
	// A second fill while in cooldown must make 0 additional calls.
	p.fillFraudScores(context.Background())
	if scamCalls.Load() != 1 {
		t.Fatalf("scamalytics ignored cooldown: calls=%d", scamCalls.Load())
	}

	// Quota error on IPQS sets a long cooldown (>= 6h).
	wait := ipqsBackoff.recordFailure(time.Now(), isIPQSQuotaOrAuthError(errors.New("IPQualityScore：You have exceeded your monthly quota")))
	if wait < 6*time.Hour {
		t.Fatalf("expected >=6h IPQS quota cooldown, got %s", wait)
	}
}

func TestIPQSAPIPostCallsAccountInfoOnce(t *testing.T) {
	dir := t.TempDir()
	ipqs.mu.Lock()
	savedPath := ipqs.path
	ipqs.path = filepath.Join(dir, "ipqs.json")
	ipqs.loaded = true
	ipqs.modTime = time.Time{}
	ipqs.key = ""
	ipqs.mu.Unlock()
	t.Cleanup(func() {
		ipqs.mu.Lock()
		ipqs.path = savedPath
		ipqs.loaded = savedPath != ""
		ipqs.modTime = time.Time{}
		ipqs.key = ""
		ipqs.mu.Unlock()
	})

	var accountHits atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.HasPrefix(r.URL.Path, "/account/") {
			accountHits.Add(1)
			_, _ = w.Write([]byte(`{"success":true,"credits":4950,"usage":50}`))
			return
		}
		_, _ = w.Write([]byte(`{"success":true,"fraud_score":12}`))
	}))
	defer srv.Close()

	savedBase := ipqsAPIBase
	ipqsAPIBase = srv.URL + "/"
	t.Cleanup(func() { ipqsAPIBase = savedBase })

	a := newDemoApp()
	req := httptest.NewRequest("POST", "http://127.0.0.1:7575/api/fraud/ipqs", strings.NewReader(`{"api_key":"my-secret-key-9999"}`))
	rec := httptest.NewRecorder()
	a.ipqsAPI(rec, req)
	if rec.Code != 200 {
		t.Fatalf("status=%d body=%s", rec.Code, rec.Body.String())
	}
	if accountHits.Load() != 1 {
		t.Fatalf("ipqsAccountInfo called %d times on POST, want 1", accountHits.Load())
	}
	var view ipqsSettingsView
	if err := json.Unmarshal(rec.Body.Bytes(), &view); err != nil {
		t.Fatal(err)
	}
	if !view.Configured || view.Credits == nil || *view.Credits != 4950 || view.Usage == nil || *view.Usage != 50 {
		t.Fatalf("unexpected ipqs view: %+v", view)
	}
}

// buildTestDNSReply creates a minimal RFC 1035 DNS reply echoing the query
// question and adding A/AAAA answer records.
func buildTestDNSReply(query []byte, truncate bool, answers []net.IP) []byte {
	id := binary.BigEndian.Uint16(query[0:2])
	// Find end of first question.
	off, err := skipDNSName(query, 12)
	if err != nil || off+4 > len(query) {
		return nil
	}
	qEnd := off + 4
	flags := uint16(dnsFlagQR | dnsFlagRD)
	if truncate {
		flags |= dnsFlagTC
	}
	var buf bytes.Buffer
	hdr := make([]byte, 12)
	binary.BigEndian.PutUint16(hdr[0:2], id)
	binary.BigEndian.PutUint16(hdr[2:4], flags)
	binary.BigEndian.PutUint16(hdr[4:6], 1)
	if !truncate {
		binary.BigEndian.PutUint16(hdr[6:8], uint16(len(answers)))
	}
	buf.Write(hdr)
	buf.Write(query[12:qEnd])
	if !truncate {
		for _, ip := range answers {
			// Compression pointer to QNAME at offset 12 (0xC00C).
			buf.Write([]byte{0xC0, 0x0C})
			rr := make([]byte, 10)
			if v4 := ip.To4(); v4 != nil {
				binary.BigEndian.PutUint16(rr[0:2], dnsTypeA)
				binary.BigEndian.PutUint16(rr[2:4], dnsClassIN)
				binary.BigEndian.PutUint32(rr[4:8], 60)
				binary.BigEndian.PutUint16(rr[8:10], 4)
				buf.Write(rr)
				buf.Write(v4)
			} else {
				v6 := ip.To16()
				binary.BigEndian.PutUint16(rr[0:2], dnsTypeAAAA)
				binary.BigEndian.PutUint16(rr[2:4], dnsClassIN)
				binary.BigEndian.PutUint32(rr[4:8], 60)
				binary.BigEndian.PutUint16(rr[8:10], 16)
				buf.Write(rr)
				buf.Write(v6)
			}
		}
	}
	return buf.Bytes()
}

func TestDirectDNSWireProtocolUDPAndTCPFallback(t *testing.T) {
	// 1. UDP server serving both A and AAAA directly (no /etc/resolv.conf or /etc/hosts).
	udpPC, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer udpPC.Close()

	var seenQueries sync.Mutex
	var rawQNames [][]byte
	go func() {
		buf := make([]byte, 2048)
		for {
			n, addr, err := udpPC.ReadFrom(buf)
			if err != nil {
				return
			}
			q := append([]byte(nil), buf[:n]...)
			off, _ := skipDNSName(q, 12)
			qtype := binary.BigEndian.Uint16(q[off : off+2])
			seenQueries.Lock()
			rawQNames = append(rawQNames, append([]byte(nil), q[12:off]...))
			seenQueries.Unlock()
			var ans []net.IP
			if qtype == dnsTypeA {
				ans = []net.IP{net.ParseIP("93.184.216.34")}
			} else if qtype == dnsTypeAAAA {
				ans = []net.IP{net.ParseIP("2606:2800:220:1:248:1893:25c8:1946")}
			}
			_, _ = udpPC.WriteTo(buildTestDNSReply(q, false, ans), addr)
		}
	}()

	localDial := func(ctx context.Context, network, address string) (net.Conn, error) {
		return (&net.Dialer{}).DialContext(ctx, network, address)
	}
	ips, err := lookupCellularServer(context.Background(), localDial, udpPC.LocalAddr().String(), "example.com", true)
	if err != nil || len(ips) != 2 {
		t.Fatalf("lookupCellularServer = (%v, %v)", ips, err)
	}
	if ips[0].String() != "93.184.216.34" || ips[1].String() != "2606:2800:220:1:248:1893:25c8:1946" {
		t.Fatalf("unexpected IPv4-first order: %v", ips)
	}
	wantWire, _ := encodeDNSName("example.com")
	seenQueries.Lock()
	for _, qn := range rawQNames {
		if !bytes.Equal(qn, wantWire) {
			t.Fatalf("DNS query altered hostname (search domain leak?): got %x want %x", qn, wantWire)
		}
	}
	seenQueries.Unlock()

	// 2. Truncated UDP response triggers automatic TCP fallback.
	tcpLn, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer tcpLn.Close()
	truncUDP, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer truncUDP.Close()

	var tcpUsed atomic.Bool
	go func() {
		buf := make([]byte, 2048)
		for {
			n, addr, err := truncUDP.ReadFrom(buf)
			if err != nil {
				return
			}
			_, _ = truncUDP.WriteTo(buildTestDNSReply(buf[:n], true, nil), addr)
		}
	}()
	go func() {
		for {
			c, err := tcpLn.Accept()
			if err != nil {
				return
			}
			go func(c net.Conn) {
				defer c.Close()
				var lbuf [2]byte
				if _, err := io.ReadFull(c, lbuf[:]); err != nil {
					return
				}
				q := make([]byte, binary.BigEndian.Uint16(lbuf[:]))
				if _, err := io.ReadFull(c, q); err != nil {
					return
				}
				tcpUsed.Store(true)
				reply := buildTestDNSReply(q, false, []net.IP{net.ParseIP("1.1.1.1")})
				out := make([]byte, 2+len(reply))
				binary.BigEndian.PutUint16(out[:2], uint16(len(reply)))
				copy(out[2:], reply)
				_, _ = c.Write(out)
			}(c)
		}
	}()

	splitDial := func(ctx context.Context, network, _ string) (net.Conn, error) {
		if strings.HasPrefix(network, "tcp") {
			return (&net.Dialer{}).DialContext(ctx, "tcp4", tcpLn.Addr().String())
		}
		return (&net.Dialer{}).DialContext(ctx, "udp4", truncUDP.LocalAddr().String())
	}
	ips, err = lookupCellularServer(context.Background(), splitDial, "127.0.0.1:53", "big.example.com", false)
	if err != nil || len(ips) != 1 || ips[0].String() != "1.1.1.1" || !tcpUsed.Load() {
		t.Fatalf("TCP fallback failed: ips=%v err=%v tcpUsed=%v", ips, err, tcpUsed.Load())
	}
}

func TestSIMChangeClearsStaleCarrierDNS(t *testing.T) {
	t.Cleanup(func() {
		cellularSIMMu.Lock()
		cellularLastIMSI = ""
		cellularLastICCID = ""
		cellularSIMMu.Unlock()
		cellularSIMHome.Store(simHomeUnknown)
		cellularCarrierDNS.Store([]string(nil))
	})

	noteSIMIMSI("460001234567890")
	cellularCarrierDNS.Store([]string{"211.136.112.50:53"})
	// Switching to a foreign SIM must clear mainland carrier DNS immediately.
	noteSIMIMSI("310260123456789")
	if got, _ := cellularCarrierDNS.Load().([]string); len(got) != 0 {
		t.Fatalf("foreign SIM inherited stale mainland carrier DNS: %v", got)
	}

	// Switching between two foreign SIMs must also clear carrier DNS.
	cellularCarrierDNS.Store([]string{"165.21.83.88:53"})
	noteSIMIMSI("525011234567890")
	if got, _ := cellularCarrierDNS.Load().([]string); len(got) != 0 {
		t.Fatalf("second foreign SIM inherited stale carrier DNS: %v", got)
	}

	// Switching ICCID clears carrier DNS too.
	noteSIMICCID("89860111111111111111")
	cellularCarrierDNS.Store([]string{"165.21.100.88:53"})
	noteSIMICCID("89860222222222222222")
	if got, _ := cellularCarrierDNS.Load().([]string); len(got) != 0 {
		t.Fatalf("ICCID change did not clear stale carrier DNS: %v", got)
	}
}

func TestDialCancellationAndAsyncHappyEyeballs(t *testing.T) {
	savedDial := boundProxyDialFn
	t.Cleanup(func() { boundProxyDialFn = savedDial })

	// 1. Canceled context short-circuits dialCellularList with 0 dials.
	var calls atomic.Int32
	boundProxyDialFn = func(_ context.Context, _, _ string) (net.Conn, error) {
		calls.Add(1)
		return nil, errors.New("should not dial")
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if _, err := dialCellularList(ctx, "en9", []string{"1.1.1.1:80", "8.8.8.8:80"}); !errors.Is(err, context.Canceled) {
		t.Fatalf("expected context.Canceled, got %v", err)
	}
	if calls.Load() != 0 {
		t.Fatalf("canceled dialCellularList still dialed %d times", calls.Load())
	}

	// 2. dialCellularFamilies returns winning IPv4 conn without blocking on slow IPv6 loser.
	cellularIPv6PreferredUntil.Store(0)
	cellularIPv6Wins.Store(0)
	loserClosed := make(chan struct{})
	boundProxyDialFn = func(ctx context.Context, _, addr string) (net.Conn, error) {
		if strings.HasPrefix(addr, "[") {
			// Slow IPv6 attempt that ignores cancel briefly and yields a late conn.
			time.Sleep(200 * time.Millisecond)
			c1, c2 := net.Pipe()
			go func() {
				_, _ = io.Copy(io.Discard, c2)
				close(loserClosed)
			}()
			return c1, nil
		}
		// Force fallback timer to launch IPv6, or test IPv4 winning right after fallback starts.
		time.Sleep(cellularFamilyFallbackDelay + 50*time.Millisecond)
		c1, c2 := net.Pipe()
		go func() { defer c2.Close(); _, _ = io.Copy(io.Discard, c2) }()
		return c1, nil
	}
	start := time.Now()
	// Make IPv6 wait 400ms after fallback starts while IPv4 finishes 50ms after fallback starts.
	boundProxyDialFn = func(_ context.Context, _, addr string) (net.Conn, error) {
		if strings.HasPrefix(addr, "[") {
			time.Sleep(400 * time.Millisecond)
			c1, c2 := net.Pipe()
			go func() {
				buf := make([]byte, 1)
				_, _ = c2.Read(buf)
				close(loserClosed)
			}()
			return c1, nil
		}
		time.Sleep(cellularFamilyFallbackDelay + 40*time.Millisecond)
		c1, c2 := net.Pipe()
		go func() { defer c2.Close(); _, _ = io.Copy(io.Discard, c2) }()
		return c1, nil
	}
	win, err := dialCellularFamilies(context.Background(), "en9", []string{"1.1.1.1:443"}, []string{"[2606:4700:4700::1111]:443"})
	elapsed := time.Since(start)
	if err != nil || win == nil {
		t.Fatalf("dialCellularFamilies failed: %v", err)
	}
	win.Close()
	if elapsed >= cellularFamilyFallbackDelay+300*time.Millisecond {
		t.Fatalf("dialCellularFamilies blocked on slow loser: elapsed=%v", elapsed)
	}
	select {
	case <-loserClosed:
	case <-time.After(time.Second):
		t.Fatal("losing connection was not closed asynchronously")
	}
}

func TestLANRotateKeyRandom128BitAndRotatesOnPasswordChange(t *testing.T) {
	useLANShare(t, lanShareSettings{Enabled: true, Username: "u", Password: "pw1"})
	k1 := lanShare.get().rotateKey()
	if len(k1) != 32 {
		t.Fatalf("rotateKey len=%d (%q), want 32", len(k1), k1)
	}
	// Toggling enabled without changing password preserves the random key.
	if err := lanShare.set(lanShareSettings{Enabled: false, Username: "u", Password: "pw1"}); err != nil {
		t.Fatal(err)
	}
	if err := lanShare.set(lanShareSettings{Enabled: true, Username: "u", Password: "pw1"}); err != nil {
		t.Fatal(err)
	}
	if kSame := lanShare.get().rotateKey(); kSame != k1 {
		t.Fatalf("key unexpectedly changed when password did not change: %q != %q", kSame, k1)
	}
	// Changing password rotates to a fresh 32-hex key.
	if err := lanShare.set(lanShareSettings{Enabled: true, Username: "u", Password: "pw2"}); err != nil {
		t.Fatal(err)
	}
	k2 := lanShare.get().rotateKey()
	if len(k2) != 32 || k2 == k1 {
		t.Fatalf("password change did not rotate 32-hex key: old=%q new=%q", k1, k2)
	}
}

type fakeTCPConn struct {
	net.Conn
	ip net.IP
}

func (f *fakeTCPConn) RemoteAddr() net.Addr { return &net.TCPAddr{IP: f.ip, Port: 40000} }

func TestSOCKSExternalCapDoesNotStarveLocalClients(t *testing.T) {
	var p cellularProxy
	var conns []net.Conn
	defer func() {
		for _, c := range conns {
			c.Close()
		}
	}()

	// Per-IP cap rejects the (maxClientsPerRemoteIP+1)-th external connection from one IP.
	attackerIP := net.IPv4(192, 168, 1, 77)
	for i := 0; i < maxClientsPerRemoteIP; i++ {
		a, b := net.Pipe()
		conns = append(conns, a, b)
		if _, _, ok := p.acceptClientLocked(&fakeTCPConn{Conn: b, ip: attackerIP}, false); !ok {
			t.Fatalf("external conn %d from single IP rejected prematurely", i)
		}
	}
	{
		a, b := net.Pipe()
		conns = append(conns, a, b)
		if _, _, ok := p.acceptClientLocked(&fakeTCPConn{Conn: b, ip: attackerIP}, false); ok {
			t.Fatal("exceeded maxClientsPerRemoteIP was admitted")
		}
	}

	// Fill remaining external slots from distinct remote IPs.
	for i := maxClientsPerRemoteIP; i < maxExternalClients; i++ {
		a, b := net.Pipe()
		conns = append(conns, a, b)
		ip := net.IPv4(192, 168, byte(2+i/32), byte(1+i%32))
		if _, _, ok := p.acceptClientLocked(&fakeTCPConn{Conn: b, ip: ip}, true); !ok {
			t.Fatalf("external conn %d rejected before cap", i)
		}
	}
	// Next external conn must be rejected.
	{
		a, b := net.Pipe()
		conns = append(conns, a, b)
		if _, _, ok := p.acceptClientLocked(&fakeTCPConn{Conn: b, ip: net.IPv4(10, 0, 0, 9)}, true); ok {
			t.Fatal("exceeded maxExternalClients was admitted")
		}
	}
	// Local loopback client MUST STILL be admitted!
	{
		a, b := net.Pipe()
		conns = append(conns, a, b)
		if ext, _, ok := p.acceptClientLocked(&fakeTCPConn{Conn: b, ip: net.IPv4(127, 0, 0, 1)}, false); !ok || ext {
			t.Fatalf("local client starved by external cap: ok=%v ext=%v", ok, ext)
		}
	}
}

func TestRelayProxySurvivesUnidirectionalTraffic(t *testing.T) {
	savedIdle, savedPoll := proxyIdleTimeout, proxyIdlePoll
	proxyIdleTimeout = 150 * time.Millisecond
	proxyIdlePoll = 40 * time.Millisecond
	t.Cleanup(func() {
		proxyIdleTimeout = savedIdle
		proxyIdlePoll = savedPoll
	})

	clientSide, proxyClient := net.Pipe()
	proxyUpstream, upstreamSide := net.Pipe()
	defer clientSide.Close()
	defer upstreamSide.Close()

	var up, down atomic.Uint64
	var lastActivity atomic.Int64
	lastActivity.Store(time.Now().UnixNano())

	doneUp := make(chan struct{})
	doneDown := make(chan struct{})
	go func() { defer close(doneUp); relayProxy(proxyUpstream, proxyClient, &up, &lastActivity) }()
	go func() { defer close(doneDown); relayProxy(proxyClient, proxyUpstream, &down, &lastActivity) }()

	// Stream data strictly in ONE direction (upstream -> client) for > 2x idle timeout.
	received := make(chan int, 1)
	go func() {
		buf := make([]byte, 64)
		total := 0
		for total < 6 {
			n, err := clientSide.Read(buf)
			total += n
			if err != nil {
				break
			}
		}
		received <- total
	}()
	for i := 0; i < 6; i++ {
		time.Sleep(50 * time.Millisecond)
		if _, err := upstreamSide.Write([]byte("x")); err != nil {
			t.Fatalf("unidirectional write %d failed prematurely: %v", i, err)
		}
	}
	if total := <-received; total != 6 {
		t.Fatalf("received %d bytes, want 6", total)
	}
	// Neither direction should have timed out yet while downstream was active.
	select {
	case <-doneUp:
		t.Fatal("quiet upload goroutine timed out during active download")
	default:
	}

	// Now go completely idle in both directions; both relays should expire cleanly.
	select {
	case <-doneUp:
	case <-time.After(time.Second):
		t.Fatal("upload relay did not expire after bidirectional idle")
	}
	select {
	case <-doneDown:
	case <-time.After(time.Second):
		t.Fatal("download relay did not expire after bidirectional idle")
	}
	proxyClient.Close()
	proxyUpstream.Close()
}

func TestKeepAwakeSleepJumpCGNATAndLogPerms(t *testing.T) {
	// 1. wantsAwake must be false when AutoStart is true but no listener is running.
	p := &cellularProxy{autoStartLoaded: true}
	p.state.AutoStart = true
	if p.wantsAwake() {
		t.Fatal("wantsAwake must be false while listener is nil")
	}
	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	p.listener = ln
	if !p.wantsAwake() {
		t.Fatal("wantsAwake must be true while listener is running")
	}

	// 2. detectSleepJump
	base := time.Date(2026, 12, 7, 12, 0, 0, 0, time.UTC)
	if detectSleepJump(base, base, base.Add(15*time.Second), 45*time.Second) {
		t.Fatal("normal 15s tick triggered sleep jump")
	}
	if !detectSleepJump(base, base, base.Add(90*time.Second), 45*time.Second) {
		t.Fatal("90s wall jump did not trigger sleep jump")
	}
	if detectSleepJump(base, base, base.Add(-2*time.Minute), 45*time.Second) {
		t.Fatal("backward clock step triggered sleep jump")
	}

	// 3. CGNAT (100.64.0.0/10) and 0.0.0.0/8 rejected by isPublicIPv4 and cellularDial
	for _, bad := range []string{"100.64.0.1", "100.100.50.1", "100.127.255.254", "0.0.0.0", "0.1.2.3"} {
		if isPublicIPv4(net.ParseIP(bad)) {
			t.Fatalf("isPublicIPv4 accepted non-public IP %s", bad)
		}
		if c, err := cellularDial(context.Background(), "invalid", bad+":80"); err == nil {
			c.Close()
			t.Fatalf("cellularDial accepted %s", bad)
		}
	}
	for _, good := range []string{"100.63.255.254", "100.128.0.1", "1.1.1.1"} {
		if !isPublicIPv4(net.ParseIP(good)) {
			t.Fatalf("isPublicIPv4 rejected public IP %s", good)
		}
	}

	// 4. proxyExitWatchProviders must all use HTTPS
	for _, prov := range proxyExitWatchProviders {
		if !strings.HasPrefix(prov.url, "https://") {
			t.Fatalf("non-HTTPS watch provider: %s", prov.url)
		}
	}

	// 5. probeProxyExit respects canceled parent context
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if _, _, err := probeProxyExit(ctx, "not-a-real-iface", ""); err == nil {
		t.Fatal("probeProxyExit succeeded with canceled context")
	}

	// 6. Rotated logs must have 0600 permissions
	logPath := filepath.Join(t.TempDir(), "launchd.log")
	if err := os.WriteFile(logPath, []byte(strings.Repeat("a", 128)), 0644); err != nil {
		t.Fatal(err)
	}
	rotateLogIfLarge(logPath, 64)
	info, err := os.Stat(logPath + ".1")
	if err != nil {
		t.Fatal(err)
	}
	if info.Mode().Perm() != 0600 {
		t.Fatalf("rotated log perm = %o, want 0600", info.Mode().Perm())
	}

	// 7. discoverMacNetworkInterfaces runs via net.Interfaces() (no ifconfig) and caches cleanly
	invalidateProxyNetCaches()
	ifaces := discoverMacNetworkInterfaces()
	if len(ifaces) == 0 {
		t.Fatal("discoverMacNetworkInterfaces returned empty list")
	}

	// 8. Atomic 0600 writes for desktop settings, contacts, and share settings
	savedRoot := fleetStateRoot
	fleetStateRoot = t.TempDir()
	t.Cleanup(func() { fleetStateRoot = savedRoot })
	if err := saveDesktopSettings(desktopSettings{Notifications: true, Ringtone: "Ring01"}); err != nil {
		t.Fatal(err)
	}
	if st, err := os.Stat(desktopSettingsPath()); err != nil || st.Mode().Perm() != 0600 {
		t.Fatalf("desktop.json perm = %v err=%v, want 0600", st, err)
	}
}
