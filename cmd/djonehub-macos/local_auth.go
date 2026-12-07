package main

import (
	"context"
	"crypto/rand"
	"crypto/subtle"
	"encoding/hex"
	"errors"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
)

const (
	localAPITokenFile   = "api-token"
	localAuthCookieName = "djonehub_token"
	localAuthHeaderName = "X-DJOneHub-Token"
)

var (
	localAuthMu    sync.RWMutex
	localAuthToken string
)

type lanAuthContextKey struct{}

// initLocalAPIToken loads or generates the 32-byte random hex bearer token
// stored at filepath.Join(stateDir, "api-token") with mode 0600.
func initLocalAPIToken(stateDir string) error {
	if stateDir == "" {
		stateDir = fleetStateDir()
	}
	if stateDir == "" {
		return errors.New("无法确定 API 令牌保存位置")
	}
	if err := os.MkdirAll(stateDir, 0700); err != nil {
		return err
	}
	path := filepath.Join(stateDir, localAPITokenFile)
	var tok string
	err := withSharedFileLock(path, func() error {
		if b, err := os.ReadFile(path); err == nil {
			if candidate := strings.TrimSpace(string(b)); len(candidate) >= 32 && !strings.ContainsAny(candidate, " \t\r\n") {
				_ = os.Chmod(path, 0600)
				tok = candidate
				return nil
			}
		}
		buf := make([]byte, 32)
		if _, err := rand.Read(buf); err != nil {
			return err
		}
		tok = hex.EncodeToString(buf)
		return writeFileAtomic(path, []byte(tok+"\n"), 0600)
	})
	if err != nil {
		return err
	}
	localAuthMu.Lock()
	localAuthToken = tok
	localAuthMu.Unlock()
	return nil
}

// localAPIToken returns the active local API bearer token, or "" when
// uninitialized (such as in standalone unit tests).
func localAPIToken() string {
	localAuthMu.RLock()
	defer localAuthMu.RUnlock()
	return localAuthToken
}

func setLocalAPITokenForTest(tok string) {
	localAuthMu.Lock()
	localAuthToken = tok
	localAuthMu.Unlock()
}

// withLANAuthorized marks a request context as already authenticated by
// lanRotateHandler or an in-process internal caller (such as localBot).
func withLANAuthorized(ctx context.Context) context.Context {
	if ctx == nil {
		ctx = context.Background()
	}
	return context.WithValue(ctx, lanAuthContextKey{}, true)
}

// isLANAuthorized reports whether ctx was tagged by withLANAuthorized.
func isLANAuthorized(ctx context.Context) bool {
	if ctx == nil {
		return false
	}
	ok, _ := ctx.Value(lanAuthContextKey{}).(bool)
	return ok
}

// appendLocalRotateToken appends ?token=<tok> (or &token=<tok>) to a local
// change-IP URL when local API authentication is initialized.
func appendLocalRotateToken(u string) string {
	tok := localAPIToken()
	if tok == "" || u == "" {
		return u
	}
	parsed, err := url.Parse(u)
	if err != nil {
		sep := "?"
		if strings.Contains(u, "?") {
			sep = "&"
		}
		return u + sep + "token=" + url.QueryEscape(tok)
	}
	q := parsed.Query()
	q.Set("token", tok)
	parsed.RawQuery = q.Encode()
	return parsed.String()
}

// setLocalAuthCookie sets the HttpOnly SameSite=Strict auth cookie for the
// embedded web console (/app/) when local API auth is active.
func setLocalAuthCookie(w http.ResponseWriter, r *http.Request) {
	tok := localAPIToken()
	if tok == "" {
		return
	}
	http.SetCookie(w, &http.Cookie{
		Name:     localAuthCookieName,
		Value:    tok,
		Path:     "/",
		HttpOnly: true,
		SameSite: http.SameSiteStrictMode,
		Secure:   r != nil && r.TLS != nil,
	})
}

// setNoStoreHeaders marks sensitive JSON/API responses as non-cacheable.
func setNoStoreHeaders(w http.ResponseWriter) {
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("Pragma", "no-cache")
}

// applyNoStoreForAPI sets Cache-Control: no-store on all /api/* responses.
func applyNoStoreForAPI(w http.ResponseWriter, r *http.Request) {
	if r != nil && strings.HasPrefix(r.URL.Path, "/api/") {
		setNoStoreHeaders(w)
	}
}

func constantTimeTokenEqual(got, want string) bool {
	if len(got) != len(want) || want == "" {
		return false
	}
	return subtle.ConstantTimeCompare([]byte(got), []byte(want)) == 1
}

// checkLocalAPIAuth validates local API requests when localAPIToken() is active
// and the request has not already been authenticated via withLANAuthorized.
// On failure it writes a 401 JSON error and returns false.
func checkLocalAPIAuth(w http.ResponseWriter, r *http.Request) bool {
	applyNoStoreForAPI(w, r)
	tok := localAPIToken()
	if tok == "" || isLANAuthorized(r.Context()) {
		return true
	}
	if auth := r.Header.Get("Authorization"); len(auth) > 7 && strings.EqualFold(auth[:7], "Bearer ") {
		if constantTimeTokenEqual(strings.TrimSpace(auth[7:]), tok) {
			return true
		}
	}
	if hdr := strings.TrimSpace(r.Header.Get(localAuthHeaderName)); hdr != "" {
		if constantTimeTokenEqual(hdr, tok) {
			return true
		}
	}
	if cookie, err := r.Cookie(localAuthCookieName); err == nil && constantTimeTokenEqual(cookie.Value, tok) {
		origin := r.Header.Get("Origin")
		originOK := origin == "" || origin == "http://"+r.Host || origin == "https://"+r.Host
		fetchOK := !strings.EqualFold(r.Header.Get("Sec-Fetch-Site"), "cross-site")
		if originOK && fetchOK {
			return true
		}
	}
	if isRotatePath(r.URL.Path) {
		if qtok := r.URL.Query().Get("token"); qtok != "" && constantTimeTokenEqual(qtok, tok) {
			return true
		}
	}
	setNoStoreHeaders(w)
	w.Header().Set("WWW-Authenticate", `Bearer realm="DJOneHub"`)
	writeError(w, http.StatusUnauthorized, "unauthorized")
	return false
}
