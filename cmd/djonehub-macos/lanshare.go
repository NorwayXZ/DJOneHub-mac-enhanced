package main

import (
	"context"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"
)

// LAN sharing opens the SOCKS ports and the change-IP link to other devices
// on the local network. Clients on this computer keep using them without a
// password; every LAN client must log in. The file is shared by all module
// workers, which rebind their ports when it changes.
const (
	lanShareFile = "lan-share.json"
	// lanControlPort serves only the change-IP link on the LAN; the control
	// API on 7575 stays on loopback.
	lanControlPort  = 7578
	lanShareRecheck = 2 * time.Second

	authRateLimitMax     = 10
	authRateLimitWindow  = time.Minute
	authRateLimitBlock   = time.Minute
	authRateLimitEntries = 1024
)

type lanShareSettings struct {
	Enabled   bool   `json:"enabled"`
	Username  string `json:"username"`
	Password  string `json:"password"`
	RotateKey string `json:"rotate_key,omitempty"`
}

type lanShareStore struct {
	mu       sync.Mutex
	loaded   bool
	path     string
	modTime  time.Time
	settings lanShareSettings
}

var lanShare lanShareStore

// authRateLimiter enforces per-IP failed authentication limits without holding
// request goroutines in sleep loops.
type authRateLimiter struct {
	mu      sync.Mutex
	entries map[string]*authRateEntry
}

type authRateEntry struct {
	windowStart time.Time
	failures    int
	blockedTill time.Time
}

var (
	lanHTTPAuthLimiter = &authRateLimiter{}
	socksAuthLimiter   = &authRateLimiter{}
)

func (l *authRateLimiter) allow(ip string, now time.Time) bool {
	if ip == "" {
		return true
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	e, ok := l.entries[ip]
	if !ok {
		return true
	}
	if !e.blockedTill.IsZero() && now.Before(e.blockedTill) {
		return false
	}
	return true
}

func (l *authRateLimiter) recordFailure(ip string, now time.Time) {
	if ip == "" {
		return
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.entries == nil {
		l.entries = map[string]*authRateEntry{}
	}
	if len(l.entries) >= authRateLimitEntries {
		for k, v := range l.entries {
			if now.Sub(v.windowStart) > authRateLimitWindow && now.After(v.blockedTill) {
				delete(l.entries, k)
			}
		}
		if len(l.entries) >= authRateLimitEntries {
			l.entries = map[string]*authRateEntry{}
		}
	}
	e, ok := l.entries[ip]
	if !ok || now.Sub(e.windowStart) > authRateLimitWindow {
		e = &authRateEntry{windowStart: now}
		l.entries[ip] = e
	}
	e.failures++
	if e.failures >= authRateLimitMax {
		e.blockedTill = now.Add(authRateLimitBlock)
	}
}

func (l *authRateLimiter) recordSuccess(ip string) {
	if ip == "" {
		return
	}
	l.mu.Lock()
	delete(l.entries, ip)
	l.mu.Unlock()
}

func (l *authRateLimiter) reset() {
	l.mu.Lock()
	l.entries = nil
	l.mu.Unlock()
}

func httpClientIP(r *http.Request) string {
	if r == nil || r.RemoteAddr == "" {
		return ""
	}
	if host, _, err := net.SplitHostPort(r.RemoteAddr); err == nil {
		return host
	}
	return r.RemoteAddr
}

func setShareSecurityHeaders(w http.ResponseWriter) {
	w.Header().Set("X-Frame-Options", "DENY")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("Referrer-Policy", "no-referrer")
	w.Header().Set("Content-Security-Policy", "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self'; img-src 'self' data:; frame-ancestors 'none'; base-uri 'none'; form-action 'none'")
}

// loadLocked rereads the file when it changed, since every module worker
// shares it in multi-module mode.
func (s *lanShareStore) loadLocked() {
	if !s.loaded {
		s.loaded = true
		if s.path == "" {
			dir, err := os.UserConfigDir()
			if err != nil {
				return
			}
			s.path = filepath.Join(dir, "DJOneHub", lanShareFile)
		}
	}
	info, err := os.Stat(s.path)
	if err != nil {
		if os.IsNotExist(err) {
			s.settings, s.modTime = lanShareSettings{}, time.Time{}
		}
		return
	}
	if info.ModTime().Equal(s.modTime) {
		return
	}
	var settings lanShareSettings
	if b, err := os.ReadFile(s.path); err == nil && json.Unmarshal(b, &settings) == nil {
		// Upgrade legacy configs without a 128-bit random rotate key.
		if settings.Enabled && settings.Username != "" && settings.Password != "" && len(settings.RotateKey) < 32 {
			settings.RotateKey = randomToken(16)
			if nb, merr := json.Marshal(settings); merr == nil {
				if writeFileAtomic(s.path, nb, 0600) == nil {
					if ni, serr := os.Stat(s.path); serr == nil {
						info = ni
					}
				}
			}
		}
		s.settings, s.modTime = settings, info.ModTime()
	}
}

func (s *lanShareStore) get() lanShareSettings {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.loadLocked()
	return s.settings
}

func (s *lanShareStore) set(settings lanShareSettings) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.loadLocked()
	if s.path == "" {
		return errors.New("无法确定设置保存位置")
	}
	if settings.Username == "" || settings.Password == "" {
		settings.RotateKey = ""
	} else if len(settings.RotateKey) < 32 {
		// Keep the existing 128-bit key if credentials did not change;
		// generate a fresh random 128-bit key on initial set or password/user change.
		if settings.Username == s.settings.Username && settings.Password == s.settings.Password && len(s.settings.RotateKey) >= 32 {
			settings.RotateKey = s.settings.RotateKey
		} else {
			settings.RotateKey = randomToken(16)
		}
	}
	b, _ := json.Marshal(settings)
	if err := writeFileAtomic(s.path, b, 0600); err != nil {
		return err
	}
	s.settings = settings
	if info, err := os.Stat(s.path); err == nil {
		s.modTime = info.ModTime()
	}
	return nil
}

// checkLogin compares in constant time; a disabled share accepts nobody.
func (s lanShareSettings) checkLogin(user, pass string) bool {
	if !s.Enabled || s.Username == "" || s.Password == "" {
		return false
	}
	u := subtle.ConstantTimeCompare([]byte(user), []byte(s.Username))
	p := subtle.ConstantTimeCompare([]byte(pass), []byte(s.Password))
	return u&p == 1
}

// lanBindAddress is where a SOCKS port listens: loopback, or every interface
// while LAN sharing is on.
func lanBindAddress(loopback string) string {
	if !lanShare.get().Enabled {
		return loopback
	}
	_, port, err := net.SplitHostPort(loopback)
	if err != nil {
		return loopback
	}
	return net.JoinHostPort("0.0.0.0", port)
}

// isLANClient is a TCP peer from another machine. In-process pipes and
// loopback peers are this computer.
func isLANClient(c net.Conn) bool {
	addr, ok := c.RemoteAddr().(*net.TCPAddr)
	return ok && !addr.IP.IsLoopback()
}

// lanAddress is this computer's address on the default (broadband or Wi-Fi)
// network. Connecting a UDP socket sends nothing.
func lanAddress() string {
	c, err := net.Dial("udp4", "223.5.5.5:53")
	if err != nil {
		return ""
	}
	defer c.Close()
	if addr, ok := c.LocalAddr().(*net.UDPAddr); ok && !addr.IP.IsLoopback() {
		return addr.IP.String()
	}
	return ""
}

// lanLinks gives the LAN form of a module's SOCKS address and change-IP
// link, or empty strings while sharing is off.
func lanLinks(socks string) (string, string) {
	settings := lanShare.get()
	ip := lanAddress()
	if !settings.Enabled || ip == "" {
		return "", ""
	}
	_, port, err := net.SplitHostPort(socks)
	if err != nil {
		return "", ""
	}
	return net.JoinHostPort(ip, port), "http://" + net.JoinHostPort(ip, strconv.Itoa(lanControlPort)) + "/r/" + port + "/" + settings.rotateKey()
}

// rotateKey returns the 128-bit (32 hex) key standing in for the LAN login in
// /r/<SOCKS port>/<key>. Changing the username or password generates a fresh
// random key, retiring every old link.
func (s lanShareSettings) rotateKey() string {
	if len(s.RotateKey) >= 32 {
		return s.RotateKey
	}
	if s.Username == "" || s.Password == "" {
		return ""
	}
	sum := sha256.Sum256([]byte("djonehub-rotate-v2\x00" + s.Username + "\x00" + s.Password))
	return hex.EncodeToString(sum[:16])
}

// shortRotatePath turns /r/<port>/<key> into the module's rotate path when
// the key matches the LAN login.
func shortRotatePath(path string) (string, bool) {
	rest, ok := strings.CutPrefix(path, "/r/")
	if !ok {
		return "", false
	}
	port, key, _ := strings.Cut(rest, "/")
	s := lanShare.get()
	want := s.rotateKey()
	if !s.Enabled || s.Username == "" || s.Password == "" || len(want) < 32 || !constantTimeTokenEqual(key, want) {
		return "", false
	}
	for _, m := range shareModules() {
		if strconv.Itoa(m.Port) == port {
			if m.ID == "" {
				return "/api/proxy/rotate", true
			}
			return "/api/modules/" + m.ID + "/proxy/rotate", true
		}
	}
	return "", false
}

type lanShareView struct {
	lanShareSettings
	Address     string `json:"address"`
	ControlPort int    `json:"control_port"`
}

func lanShareAPI(w http.ResponseWriter, r *http.Request) {
	if r.Method == http.MethodPost {
		var body lanShareSettings
		if err := json.NewDecoder(io.LimitReader(r.Body, 4096)).Decode(&body); err != nil {
			writeError(w, 400, "invalid request")
			return
		}
		body.Username, body.Password = strings.TrimSpace(body.Username), strings.TrimSpace(body.Password)
		if body.Enabled && (body.Username == "" || body.Password == "") {
			writeError(w, 400, "请先填写用户名和密码")
			return
		}
		// Never trust a caller-supplied rotate key; always manage rotation server-side.
		body.RotateKey = ""
		if err := lanShare.set(body); err != nil {
			writeError(w, 500, err.Error())
			return
		}
		log.Printf("LAN sharing %s", map[bool]string{true: "enabled", false: "disabled"}[body.Enabled])
	}
	writeJSON(w, 200, lanShareView{lanShareSettings: lanShare.get(), Address: lanAddress(), ControlPort: lanControlPort})
}

// lanRotateHandler admits only the change-IP link, and only with the LAN
// login, given as ?user=&pass= (fingerprint browsers take a bare URL) or as
// HTTP basic auth.
func lanRotateHandler(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		setShareSecurityHeaders(w)
		if r.URL.Path == "/share" || r.URL.Path == "/share/" || r.URL.Path == "/share/api" {
			sharePageHandler(w, r)
			return
		}
		clientIP := httpClientIP(r)
		if !lanHTTPAuthLimiter.allow(clientIP, time.Now()) {
			setNoStoreHeaders(w)
			writeError(w, http.StatusTooManyRequests, "尝试次数过多，请稍后再试")
			return
		}
		if strings.HasPrefix(r.URL.Path, "/r/") {
			path, ok := shortRotatePath(r.URL.Path)
			if !ok {
				lanHTTPAuthLimiter.recordFailure(clientIP, time.Now())
				writeError(w, 404, "换 IP 链接无效：局域网密码改过的话，请复制新链接")
				return
			}
			lanHTTPAuthLimiter.recordSuccess(clientIP)
			r = r.Clone(withLANAuthorized(r.Context()))
			r.URL.Path, r.URL.RawPath = path, ""
			r.Header.Del("Authorization")
			next.ServeHTTP(w, r)
			return
		}
		if !isRotatePath(r.URL.Path) {
			writeError(w, 404, "局域网只开放换 IP 链接")
			return
		}
		user, pass, ok := r.BasicAuth()
		query := r.URL.Query()
		if !ok {
			user, pass = query.Get("user"), query.Get("pass")
		}
		// A friend allowed to change IP may use the link of a module the
		// account covers, without clean-IP credit burn privileges.
		if a, ok := shareLogin(user, pass); ok {
			lanHTTPAuthLimiter.recordSuccess(clientIP)
			if !a.AllowRotate {
				writeError(w, 403, "这个账号不允许换 IP")
				return
			}
			module := ""
			if id, found := strings.CutPrefix(r.URL.Path, "/api/modules/"); found {
				module, _, _ = strings.Cut(id, "/")
			}
			if len(a.Modules) > 0 && module == "" {
				writeError(w, 403, "这个账号不能用这个模块")
				return
			}
			if allowed, why := shareAllowed(a, module, time.Now()); !allowed {
				writeError(w, 403, why)
				return
			}
			query.Del("clean")
		} else if lanShare.get().checkLogin(user, pass) {
			lanHTTPAuthLimiter.recordSuccess(clientIP)
		} else {
			lanHTTPAuthLimiter.recordFailure(clientIP, time.Now())
			writeError(w, 401, "用户名或密码不对")
			return
		}
		query.Del("user")
		query.Del("pass")
		r = r.Clone(withLANAuthorized(r.Context()))
		r.URL.RawQuery = query.Encode()
		r.Header.Del("Authorization")
		next.ServeHTTP(w, r)
	})
}

// runLANControl serves the change-IP link and the friend share page on the
// LAN while LAN sharing or any friend account is on.
func runLANControl(ctx context.Context, handler http.Handler) {
	var server *http.Server
	lastErr := ""
	stop := func() {
		if server != nil {
			_ = server.Close()
			server = nil
			log.Printf("LAN change-IP link closed")
		}
	}
	defer stop()
	ticker := time.NewTicker(lanShareRecheck)
	defer ticker.Stop()
	for {
		enabled := lanShare.get().Enabled || shareAnyEnabled()
		if enabled && server == nil {
			l, err := net.Listen("tcp4", net.JoinHostPort("0.0.0.0", strconv.Itoa(lanControlPort)))
			if err != nil {
				if err.Error() != lastErr {
					lastErr = err.Error()
					log.Printf("LAN change-IP link: %v", err)
				}
			} else {
				lastErr = ""
				server = &http.Server{Handler: lanRotateHandler(handler), ReadHeaderTimeout: 5 * time.Second}
				go func(s *http.Server) { _ = s.Serve(l) }(server)
				log.Printf("LAN change-IP link listening on %s", l.Addr())
			}
		} else if !enabled {
			stop()
		}
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
		}
	}
}
