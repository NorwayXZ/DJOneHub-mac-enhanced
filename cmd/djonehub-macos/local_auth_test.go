package main

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestInitLocalAPITokenCreatesReloadsAndProtectsPermissions(t *testing.T) {
	saved := localAPIToken()
	t.Cleanup(func() { setLocalAPITokenForTest(saved) })
	setLocalAPITokenForTest("")

	dir := t.TempDir()
	if err := initLocalAPIToken(dir); err != nil {
		t.Fatalf("initLocalAPIToken: %v", err)
	}
	tok1 := localAPIToken()
	if len(tok1) != 64 {
		t.Fatalf("expected 64-char hex token, got len=%d (%q)", len(tok1), tok1)
	}
	path := filepath.Join(dir, localAPITokenFile)
	info, err := os.Stat(path)
	if err != nil {
		t.Fatalf("stat token file: %v", err)
	}
	if info.Mode().Perm() != 0600 {
		t.Fatalf("token file perm = %o, want 0600", info.Mode().Perm())
	}

	// Re-initializing against the same stateDir must load the same token.
	setLocalAPITokenForTest("")
	if err := initLocalAPIToken(dir); err != nil {
		t.Fatalf("reload initLocalAPIToken: %v", err)
	}
	if tok2 := localAPIToken(); tok2 != tok1 {
		t.Fatalf("reloaded token mismatch: %q != %q", tok2, tok1)
	}
}

func TestCheckLocalAPIAuthUninitializedAllows(t *testing.T) {
	saved := localAPIToken()
	t.Cleanup(func() { setLocalAPITokenForTest(saved) })
	setLocalAPITokenForTest("")

	req := httptest.NewRequest("GET", "http://127.0.0.1:7575/api/status", nil)
	rec := httptest.NewRecorder()
	if !checkLocalAPIAuth(rec, req) {
		t.Fatalf("uninitialized auth rejected request: %d %s", rec.Code, rec.Body.String())
	}
	if got := rec.Header().Get("Cache-Control"); got != "no-store" {
		t.Fatalf("expected Cache-Control: no-store on /api/*, got %q", got)
	}
}

func TestCheckLocalAPIAuthMethodsAndRejection(t *testing.T) {
	saved := localAPIToken()
	t.Cleanup(func() { setLocalAPITokenForTest(saved) })
	const tok = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
	setLocalAPITokenForTest(tok)

	// 1. Missing credentials -> 401 JSON + Cache-Control: no-store
	{
		req := httptest.NewRequest("GET", "http://127.0.0.1:7575/api/status", nil)
		rec := httptest.NewRecorder()
		if checkLocalAPIAuth(rec, req) {
			t.Fatal("accepted unauthenticated request")
		}
		if rec.Code != http.StatusUnauthorized {
			t.Fatalf("status = %d, want 401", rec.Code)
		}
		if rec.Header().Get("Cache-Control") != "no-store" {
			t.Fatalf("missing Cache-Control: no-store")
		}
		var body map[string]string
		if err := json.Unmarshal(rec.Body.Bytes(), &body); err != nil || body["error"] == "" {
			t.Fatalf("expected JSON error body, got %q", rec.Body.String())
		}
	}

	// 2. Authorization: Bearer <tok>
	{
		req := httptest.NewRequest("GET", "http://127.0.0.1:7575/api/status", nil)
		req.Header.Set("Authorization", "Bearer "+tok)
		rec := httptest.NewRecorder()
		if !checkLocalAPIAuth(rec, req) {
			t.Fatalf("rejected valid Bearer token: %d", rec.Code)
		}
	}

	// 3. X-DJOneHub-Token
	{
		req := httptest.NewRequest("POST", "http://127.0.0.1:7575/api/proxy", nil)
		req.Header.Set("X-DJOneHub-Token", tok)
		rec := httptest.NewRecorder()
		if !checkLocalAPIAuth(rec, req) {
			t.Fatalf("rejected valid X-DJOneHub-Token: %d", rec.Code)
		}
	}

	// 4. Cookie: same-origin or empty Origin allowed; cross-origin or Sec-Fetch-Site: cross-site rejected
	{
		req := httptest.NewRequest("GET", "http://127.0.0.1:7575/api/status", nil)
		req.AddCookie(&http.Cookie{Name: localAuthCookieName, Value: tok})
		rec := httptest.NewRecorder()
		if !checkLocalAPIAuth(rec, req) {
			t.Fatal("rejected valid cookie with empty Origin")
		}
	}
	{
		req := httptest.NewRequest("POST", "http://127.0.0.1:7575/api/proxy", nil)
		req.AddCookie(&http.Cookie{Name: localAuthCookieName, Value: tok})
		req.Header.Set("Origin", "http://127.0.0.1:7575")
		req.Header.Set("Sec-Fetch-Site", "same-origin")
		rec := httptest.NewRecorder()
		if !checkLocalAPIAuth(rec, req) {
			t.Fatal("rejected valid cookie with matching Origin")
		}
	}
	{
		req := httptest.NewRequest("POST", "http://127.0.0.1:7575/api/proxy", nil)
		req.AddCookie(&http.Cookie{Name: localAuthCookieName, Value: tok})
		req.Header.Set("Origin", "https://evil.example")
		rec := httptest.NewRecorder()
		if checkLocalAPIAuth(rec, req) {
			t.Fatal("accepted cookie with cross-origin Origin header")
		}
	}
	{
		req := httptest.NewRequest("POST", "http://127.0.0.1:7575/api/proxy", nil)
		req.AddCookie(&http.Cookie{Name: localAuthCookieName, Value: tok})
		req.Header.Set("Sec-Fetch-Site", "cross-site")
		rec := httptest.NewRecorder()
		if checkLocalAPIAuth(rec, req) {
			t.Fatal("accepted cookie with Sec-Fetch-Site: cross-site")
		}
	}

	// 5. Query ?token= accepted ONLY on rotate paths
	for _, p := range []string{"/api/proxy/rotate", "/api/modules/slot-1/proxy/rotate"} {
		req := httptest.NewRequest("GET", "http://127.0.0.1:7575"+p+"?token="+tok, nil)
		rec := httptest.NewRecorder()
		if !checkLocalAPIAuth(rec, req) {
			t.Fatalf("rejected query token on rotate path %s", p)
		}
	}
	for _, p := range []string{"/api/status", "/api/proxy", "/api/sms"} {
		req := httptest.NewRequest("GET", "http://127.0.0.1:7575"+p+"?token="+tok, nil)
		rec := httptest.NewRecorder()
		if checkLocalAPIAuth(rec, req) {
			t.Fatalf("accepted query token on non-rotate path %s", p)
		}
	}

	// 6. withLANAuthorized bypasses local token check
	{
		req := httptest.NewRequest("GET", "http://127.0.0.1:7575/api/proxy/rotate", nil)
		req = req.WithContext(withLANAuthorized(context.Background()))
		rec := httptest.NewRecorder()
		if !checkLocalAPIAuth(rec, req) {
			t.Fatal("rejected LAN-authorized context")
		}
	}
}

func TestSetLocalAuthCookieAndAppendRotateToken(t *testing.T) {
	saved := localAPIToken()
	t.Cleanup(func() { setLocalAPITokenForTest(saved) })
	setLocalAPITokenForTest("")

	if got := appendLocalRotateToken("http://127.0.0.1:7575/api/proxy/rotate"); got != "http://127.0.0.1:7575/api/proxy/rotate" {
		t.Fatalf("uninitialized appendLocalRotateToken = %q", got)
	}

	const tok = "abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789"
	setLocalAPITokenForTest(tok)

	if got := appendLocalRotateToken("http://127.0.0.1:7575/api/proxy/rotate"); got != "http://127.0.0.1:7575/api/proxy/rotate?token="+tok {
		t.Fatalf("appendLocalRotateToken = %q", got)
	}
	if got := appendLocalRotateToken("http://127.0.0.1:7575/api/proxy/rotate?wait=12"); !strings.Contains(got, "wait=12") || !strings.Contains(got, "token="+tok) {
		t.Fatalf("appendLocalRotateToken with query = %q", got)
	}

	rec := httptest.NewRecorder()
	req := httptest.NewRequest("GET", "http://127.0.0.1:7575/app/", nil)
	setLocalAuthCookie(rec, req)
	cookies := rec.Result().Cookies()
	if len(cookies) != 1 {
		t.Fatalf("expected 1 cookie, got %d", len(cookies))
	}
	c := cookies[0]
	if c.Name != localAuthCookieName || c.Value != tok || !c.HttpOnly || c.SameSite != http.SameSiteStrictMode || c.Path != "/" {
		t.Fatalf("unexpected cookie attributes: %+v", c)
	}
}
