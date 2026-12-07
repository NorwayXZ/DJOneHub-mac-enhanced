package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

// Fraud scores come from Scamalytics' public IP page (0-100 plus a risk
// level), the figure fingerprint-browser users usually check. The lookup goes
// over the Mac's default route so it costs no cellular data; it only reveals
// that this Mac asked about the IP.
const (
	fraudLookupURL       = "https://scamalytics.com/ip/"
	fraudRefreshAge      = 12 * time.Hour
	fraudLookupGap       = 2 * time.Second
	fraudBackfillMax     = 30
	maxFraudCacheEntries = 2000
)

var (
	lookupFraudScoreFn = lookupFraudScore
	lookupIPQSFn       = lookupIPQS
)

type fraudBackoff struct {
	mu       sync.Mutex
	failures int
	nextTry  time.Time
	base     time.Duration
	maxWait  time.Duration
}

var (
	scamBackoff = fraudBackoff{base: 15 * time.Minute, maxWait: 6 * time.Hour}
	ipqsBackoff = fraudBackoff{base: 15 * time.Minute, maxWait: 12 * time.Hour}
)

func (b *fraudBackoff) inCooldown(now time.Time) bool {
	b.mu.Lock()
	defer b.mu.Unlock()
	return !b.nextTry.IsZero() && now.Before(b.nextTry)
}

func (b *fraudBackoff) recordFailure(now time.Time, longCooldown bool) time.Duration {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.failures++
	wait := b.base
	if wait <= 0 {
		wait = 15 * time.Minute
	}
	maxWait := b.maxWait
	if maxWait < wait {
		maxWait = 6 * time.Hour
	}
	for i := 1; i < b.failures && wait < maxWait; i++ {
		wait *= 2
	}
	if longCooldown && wait < 6*time.Hour {
		wait = 6 * time.Hour
	}
	if wait > maxWait {
		wait = maxWait
	}
	b.nextTry = now.Add(wait)
	return wait
}

func (b *fraudBackoff) reset() {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.failures = 0
	b.nextTry = time.Time{}
}

func isIPQSQuotaOrAuthError(err error) bool {
	if err == nil {
		return false
	}
	lower := strings.ToLower(err.Error())
	for _, needle := range []string{
		"http 401", "http 402", "http 403", "http 429",
		"quota", "credit", "exceeded", "limit", "invalid", "suspended", "unauthorized", "key",
	} {
		if strings.Contains(lower, needle) {
			return true
		}
	}
	return false
}

// Cross-module shared fraud score cache so multiple modules landing on the same
// carrier CGNAT IP reuse fresh scores instead of re-billing IPQS.
type fraudCacheEntry struct {
	FraudScore   *int     `json:"fraud_score,omitempty"`
	FraudRisk    string   `json:"fraud_risk,omitempty"`
	FraudChecked string   `json:"fraud_checked,omitempty"`
	IPQSScore    *int     `json:"ipqs_score,omitempty"`
	IPQSFlags    []string `json:"ipqs_flags,omitempty"`
	IPQSChecked  string   `json:"ipqs_checked,omitempty"`
	UpdatedAt    string   `json:"updated_at,omitempty"`
}

type fraudCacheFile struct {
	IPs map[string]fraudCacheEntry `json:"ips"`
}

var fraudCacheStore = settingsFile[fraudCacheFile]{name: "fraud-score-cache.json"}

func lookupCachedFraud(ip string, now time.Time) (int, string, string, bool) {
	if ip == "" {
		return 0, "", "", false
	}
	var (
		score   int
		risk    string
		checked string
		ok      bool
	)
	fraudCacheStore.read(func(f fraudCacheFile) {
		e, found := f.IPs[ip]
		if !found || e.FraudScore == nil {
			return
		}
		ts, err := time.Parse(time.RFC3339, e.FraudChecked)
		if err != nil || now.Sub(ts) >= fraudRefreshAge {
			return
		}
		score, risk, checked, ok = *e.FraudScore, e.FraudRisk, e.FraudChecked, true
	})
	return score, risk, checked, ok
}

func lookupCachedIPQS(ip string, now time.Time) (int, []string, string, bool) {
	if ip == "" {
		return 0, nil, "", false
	}
	var (
		score   int
		flags   []string
		checked string
		ok      bool
	)
	fraudCacheStore.read(func(f fraudCacheFile) {
		e, found := f.IPs[ip]
		if !found || e.IPQSScore == nil {
			return
		}
		ts, err := time.Parse(time.RFC3339, e.IPQSChecked)
		if err != nil || now.Sub(ts) >= ipqsRefreshAge {
			return
		}
		score, checked, ok = *e.IPQSScore, e.IPQSChecked, true
		if len(e.IPQSFlags) > 0 {
			flags = append([]string(nil), e.IPQSFlags...)
		}
	})
	return score, flags, checked, ok
}

func pruneFraudCache(f *fraudCacheFile) {
	if len(f.IPs) <= maxFraudCacheEntries {
		return
	}
	type pair struct {
		ip string
		at string
	}
	items := make([]pair, 0, len(f.IPs))
	for ip, e := range f.IPs {
		items = append(items, pair{ip: ip, at: e.UpdatedAt})
	}
	sort.Slice(items, func(i, j int) bool { return items[i].at < items[j].at })
	excess := len(items) - maxFraudCacheEntries
	for i := 0; i < excess; i++ {
		delete(f.IPs, items[i].ip)
	}
}

func saveCachedFraud(ip string, score int, risk, checked string) {
	if ip == "" {
		return
	}
	_ = fraudCacheStore.update(func(f *fraudCacheFile) {
		if f.IPs == nil {
			f.IPs = map[string]fraudCacheEntry{}
		}
		e := f.IPs[ip]
		s := score
		e.FraudScore, e.FraudRisk, e.FraudChecked = &s, risk, checked
		e.UpdatedAt = checked
		f.IPs[ip] = e
		pruneFraudCache(f)
	})
}

func saveCachedIPQS(ip string, score int, flags []string, checked string) {
	if ip == "" {
		return
	}
	clonedFlags := append([]string(nil), flags...)
	_ = fraudCacheStore.update(func(f *fraudCacheFile) {
		if f.IPs == nil {
			f.IPs = map[string]fraudCacheEntry{}
		}
		e := f.IPs[ip]
		s := score
		e.IPQSScore, e.IPQSFlags, e.IPQSChecked = &s, clonedFlags, checked
		e.UpdatedAt = checked
		f.IPs[ip] = e
		pruneFraudCache(f)
	})
}

func (p *cellularProxy) applyCachedFraudScores(ip string) {
	if ip == "" {
		return
	}
	now := time.Now()
	sScore, sRisk, sChecked, hasScam := lookupCachedFraud(ip, now)
	iScore, iFlags, iChecked, hasIPQS := lookupCachedIPQS(ip, now)
	if !hasScam && !hasIPQS {
		return
	}
	p.storeVisit(ip, func(v *proxyIPVisit) {
		if hasScam && v.FraudScore == nil {
			s := sScore
			v.FraudScore, v.FraudRisk, v.FraudChecked = &s, sRisk, sChecked
		}
		if hasIPQS && v.IPQSScore == nil {
			s := iScore
			v.IPQSScore, v.IPQSFlags, v.IPQSChecked = &s, append([]string(nil), iFlags...), iChecked
		}
	})
}

var (
	reFraudScore = regexp.MustCompile(`"score"\s*:\s*"(\d{1,3})"`)
	reFraudRisk  = regexp.MustCompile(`"risk"\s*:\s*"([a-z ]+)"`)
)

func parseFraudPage(page string) (int, string, error) {
	m := reFraudScore.FindStringSubmatch(page)
	if m == nil {
		return 0, "", errors.New("fraud score not found on page")
	}
	score, _ := strconv.Atoi(m[1])
	if score > 100 {
		return 0, "", fmt.Errorf("fraud score out of range: %d", score)
	}
	risk := ""
	if r := reFraudRisk.FindStringSubmatch(page); r != nil {
		risk = r[1]
	}
	return score, risk, nil
}

func lookupFraudScore(ctx context.Context, ip string) (int, string, error) {
	ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	req, _ := http.NewRequestWithContext(ctx, "GET", fraudLookupURL+ip, nil)
	req.Header.Set("User-Agent", "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0 Safari/537.36")
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		return 0, "", err
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return 0, "", fmt.Errorf("fraud lookup HTTP %d", resp.StatusCode)
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, 2<<20))
	if err != nil {
		return 0, "", err
	}
	return parseFraudPage(string(body))
}

// knownFraud returns the most recent visit of ip that has a Scamalytics score.
func knownFraud(visits []proxyIPVisit, ip string) *proxyIPVisit {
	return lastScored(visits, ip, scamalyticsSource.has)
}

// knownIPQS returns the most recent visit of ip that has an IPQS score.
func knownIPQS(visits []proxyIPVisit, ip string) *proxyIPVisit {
	return lastScored(visits, ip, ipqsSource.has)
}

func lastScored(visits []proxyIPVisit, ip string, has func(*proxyIPVisit) bool) *proxyIPVisit {
	for i := len(visits) - 1; i >= 0; i-- {
		if visits[i].IP == ip && has(&visits[i]) {
			return &visits[i]
		}
	}
	return nil
}

// fraudSource describes one score provider stored on history visits.
type fraudSource struct {
	has     func(*proxyIPVisit) bool
	checked func(*proxyIPVisit) string
	refresh time.Duration
	max     int
}

var (
	scamalyticsSource = fraudSource{
		has:     func(v *proxyIPVisit) bool { return v.FraudScore != nil },
		checked: func(v *proxyIPVisit) string { return v.FraudChecked },
		refresh: fraudRefreshAge,
		max:     fraudBackfillMax,
	}
	ipqsSource = fraudSource{
		has:     func(v *proxyIPVisit) bool { return v.IPQSScore != nil },
		checked: func(v *proxyIPVisit) string { return v.IPQSChecked },
		refresh: ipqsRefreshAge,
		max:     ipqsBackfillMax,
	}
)

// fraudTargets lists IPs to look up, newest first: the current IP when its
// score is missing or stale, then history IPs that never got one.
func fraudTargets(visits []proxyIPVisit, current string, now time.Time, src fraudSource) []string {
	var out []string
	seen := map[string]bool{}
	if current != "" {
		seen[current] = true
		known := lastScored(visits, current, src.has)
		var checked time.Time
		if known != nil {
			checked, _ = time.Parse(time.RFC3339, src.checked(known))
		}
		if known == nil || now.Sub(checked) >= src.refresh {
			out = append(out, current)
		}
	}
	for i := len(visits) - 1; i >= 0 && len(out) < src.max; i-- {
		ip := visits[i].IP
		if seen[ip] {
			continue
		}
		seen[ip] = true
		if lastScored(visits, ip, src.has) == nil {
			out = append(out, ip)
		}
	}
	return out
}

// fillFraudScores looks up missing or stale scores one at a time (Scamalytics,
// then IPQS when a key is set) and stores them on every visit of that IP.
// Only one fill runs at a time.
func (p *cellularProxy) fillFraudScores(ctx context.Context) {
	if !p.fraudFilling.CompareAndSwap(false, true) {
		return
	}
	defer p.fraudFilling.Store(false)
	p.mu.Lock()
	p.loadHistoryLocked()
	scam := fraudTargets(p.state.History, p.state.PublicIP, time.Now(), scamalyticsSource)
	var viaIPQS []string
	key := ipqs.apiKey()
	if key != "" {
		viaIPQS = fraudTargets(p.state.History, p.state.PublicIP, time.Now(), ipqsSource)
	}
	p.mu.Unlock()
	first := true
	pause := func() bool {
		if first {
			first = false
			return true
		}
		select {
		case <-ctx.Done():
			return false
		case <-time.After(fraudLookupGap):
			return true
		}
	}
	store := func(ip string, set func(v *proxyIPVisit)) {
		p.mu.Lock()
		defer p.mu.Unlock()
		for j := range p.state.History {
			if p.state.History[j].IP == ip {
				set(&p.state.History[j])
			}
		}
		if p.state.HistoryError == "" {
			p.saveHistoryLocked()
		}
	}
	for _, ip := range scam {
		now := time.Now()
		if score, risk, checked, ok := lookupCachedFraud(ip, now); ok {
			store(ip, func(v *proxyIPVisit) { s := score; v.FraudScore, v.FraudRisk, v.FraudChecked = &s, risk, checked })
			continue
		}
		if scamBackoff.inCooldown(now) {
			break
		}
		if !pause() {
			return
		}
		score, risk, err := lookupFraudScoreFn(ctx, ip)
		if err != nil {
			wait := scamBackoff.recordFailure(time.Now(), false)
			logQuietly("fraud-scam", "fraud score lookup for %s failed: %v (backing off %s)", ip, err, wait)
			// Stop backfilling on block/error instead of retrying every history IP.
			break
		}
		scamBackoff.reset()
		checked := time.Now().UTC().Format(time.RFC3339)
		store(ip, func(v *proxyIPVisit) { s := score; v.FraudScore, v.FraudRisk, v.FraudChecked = &s, risk, checked })
		saveCachedFraud(ip, score, risk, checked)
	}
	for _, ip := range viaIPQS {
		now := time.Now()
		if score, flags, checked, ok := lookupCachedIPQS(ip, now); ok {
			store(ip, func(v *proxyIPVisit) {
				s := score
				v.IPQSScore, v.IPQSFlags, v.IPQSChecked = &s, append([]string(nil), flags...), checked
			})
			continue
		}
		if ipqsBackoff.inCooldown(now) {
			return
		}
		if !pause() {
			return
		}
		r, err := lookupIPQSFn(ctx, key, ip)
		if err != nil {
			wait := ipqsBackoff.recordFailure(time.Now(), isIPQSQuotaOrAuthError(err))
			logQuietly("fraud-ipqs", "IPQS lookup for %s failed: %v (backing off %s)", ip, err, wait)
			// Out of credits or a revoked key fails every lookup the same way.
			return
		}
		ipqsBackoff.reset()
		checked := time.Now().UTC().Format(time.RFC3339)
		flags := r.flags()
		store(ip, func(v *proxyIPVisit) {
			s := r.FraudScore
			v.IPQSScore, v.IPQSFlags, v.IPQSChecked = &s, append([]string(nil), flags...), checked
		})
		saveCachedIPQS(ip, r.FraudScore, flags, checked)
	}
}
