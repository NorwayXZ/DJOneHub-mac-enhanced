package main

import (
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"
)

// moduleHeader carries the module the App's page is showing. Requests with it
// go to that module's worker, so every page works on any module; without it
// the supervisor keeps its single-module fallback.
const moduleHeader = "X-DJOneHub-Module"

// callOwnerFresh is how long a call status sweep decides where call control goes.
const callOwnerFresh = 3 * time.Second

func fleetRequestTimeout(method, path string) time.Duration {
	switch {
	case method == "GET" && (path == "/api/proxy" || path == "/api/health"):
		return 1500 * time.Millisecond
	case method == "GET" && (path == "/api/sms" || path == "/api/sms/sent" || path == "/api/calls/status"):
		return 4 * time.Second
	case strings.HasPrefix(path, "/api/forwarding/calls"), strings.HasPrefix(path, "/api/voice/provision"),
		strings.HasPrefix(path, "/api/esim/download"), strings.HasPrefix(path, "/api/esim/switch"), strings.HasPrefix(path, "/api/module/setup"), strings.HasPrefix(path, "/api/band"):
		// Carrier and module operations that legitimately take minutes.
		return 7 * time.Minute
	}
	return 27 * time.Second
}

type fleetTarget struct {
	id, name string
	worker   fleetProcess
}

// targets lists the running module workers in binding order.
func (c *fleetController) targets() []fleetTarget {
	c.mu.Lock()
	defer c.mu.Unlock()
	out := []fleetTarget{}
	for _, b := range c.registry.Bindings {
		if w := c.workers[b.ID]; w != nil {
			name := b.Name
			if name == "" {
				name = b.ID
			}
			out = append(out, fleetTarget{id: b.ID, name: name, worker: w})
		}
	}
	return out
}

func (c *fleetController) hasWorker(id string) bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	return id != "" && c.workers[id] != nil
}

// route handles requests that are not addressed to one module by path:
// merged SMS and call status, call control for the module with the call,
// and anything a page sends with moduleHeader. false leaves the request to
// the single-module fallback.
func (c *fleetController) route(w http.ResponseWriter, r *http.Request) bool {
	selected := r.Header.Get(moduleHeader)
	switch {
	case r.Method == "GET" && r.URL.Path == "/api/sms":
		c.mergedSMS(w, "/api/sms", "timestamp")
		return true
	case r.Method == "GET" && r.URL.Path == "/api/sms/sent":
		c.mergedSMS(w, "/api/sms/sent", "sent_at")
		return true
	case r.Method == "GET" && r.URL.Path == "/api/calls/status":
		c.mergedCalls(w)
		return true
	case r.Method == "POST" && r.URL.Path == "/api/calls/audio/host/register":
		c.registerAudioHost(w, r)
		return true
	case strings.HasPrefix(r.URL.Path, "/api/calls/") && r.URL.Path != "/api/calls/dial":
		if owner := c.currentCallOwner(); owner != "" {
			c.forward(w, r, owner, r.URL.RequestURI())
			return true
		}
	}
	if c.hasWorker(selected) {
		c.forward(w, r, selected, r.URL.RequestURI())
		return true
	}
	if selected != "" && r.Method == "GET" && r.URL.Path == "/api/esim" && !isReaderRequest(r) {
		c.offlineESIM(w, selected)
		return true
	}
	return false
}

func (c *fleetController) isAllowedModuleID(id string) bool {
	if id == "" || strings.ContainsAny(id, "/\\\x00") || strings.Contains(id, "..") {
		return false
	}
	if fleetIDPattern.MatchString(id) {
		return true
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	for _, b := range c.registry.Bindings {
		if b.ID == id {
			return true
		}
	}
	return false
}

// offlineESIM answers the eSIM page of a module whose worker is not running
// with the profiles read last time and the reason, instead of an endless wait.
func (c *fleetController) offlineESIM(w http.ResponseWriter, id string) {
	if !c.isAllowedModuleID(id) {
		writeError(w, http.StatusBadRequest, "invalid module id")
		return
	}
	c.mu.Lock()
	_, connected := c.devices[id]
	needsConfirm := connected && c.approved[id] != c.devices[id].Session
	c.mu.Unlock()
	reason := "模块后台正在启动，几秒后自动恢复；恢复前不能切换号码。"
	switch {
	case !connected:
		reason = "这个模块现在没有连接（没插好、线松了或分线器没供电），下面是上次读到的号码；插好后才能切换。"
	case needsConfirm:
		reason = "这个模块还没确认绑定，请先在代理页确认；下面是上次读到的号码。"
	}
	data, err := os.ReadFile(filepath.Join(filepath.Dir(c.path), "modules", id, "esim-overview.json"))
	var overview map[string]any
	if err != nil || json.Unmarshal(data, &overview) != nil {
		writeError(w, http.StatusServiceUnavailable, reason)
		return
	}
	overview["offline"] = reason
	overview["capabilities"] = allCardCapabilities()
	writeJSON(w, http.StatusOK, overview)
}

// sweep asks every worker for path at once.
func (c *fleetController) sweep(path string) map[string][]byte {
	targets := c.targets()
	out := map[string][]byte{}
	var mu sync.Mutex
	var wg sync.WaitGroup
	for _, t := range targets {
		wg.Add(1)
		go func(t fleetTarget) {
			defer wg.Done()
			code, data, err := t.worker.Request("GET", path, nil)
			if err == nil && code == 200 {
				mu.Lock()
				out[t.id] = data
				mu.Unlock()
			}
		}(t)
	}
	wg.Wait()
	return out
}

func (c *fleetController) moduleNames() map[string]string {
	names := map[string]string{}
	for _, t := range c.targets() {
		names[t.id] = t.name
	}
	return names
}

func recordTime(item map[string]any, key string) time.Time {
	s, _ := item[key].(string)
	t, _ := time.Parse(time.RFC3339Nano, s)
	return t
}

// mergedSMS lists every module's received (or sent) messages, newest first,
// each tagged with its module.
func (c *fleetController) mergedSMS(w http.ResponseWriter, path, timeKey string) {
	names := c.moduleNames()
	all := []map[string]any{}
	for id, data := range c.sweep(path) {
		var items []map[string]any
		if json.Unmarshal(data, &items) != nil {
			continue
		}
		for _, item := range items {
			item["module_id"], item["module_name"] = id, names[id]
			all = append(all, item)
		}
	}
	sort.SliceStable(all, func(i, j int) bool { return recordTime(all[i], timeKey).After(recordTime(all[j], timeKey)) })
	writeJSON(w, 200, all)
}

func callPriority(call map[string]any) int {
	switch call["state"] {
	case "active", "held":
		return 3
	case "incoming", "waiting":
		return 2
	case nil:
		return 0
	}
	return 1
}

// mergedCalls reports the most urgent call of any module (a call in progress
// before a ringing one) and every module's history, and remembers which
// module call control goes to.
func (c *fleetController) mergedCalls(w http.ResponseWriter) {
	names := c.moduleNames()
	responses := c.sweep("/api/calls/status")
	var active map[string]any
	var audio, host any
	owner := ""
	history := []map[string]any{}
	errorsSeen := []string{}
	polling := len(responses) > 0
	ids := make([]string, 0, len(responses))
	for id := range responses {
		ids = append(ids, id)
	}
	sort.Strings(ids)
	for _, id := range ids {
		var status struct {
			Active  map[string]any   `json:"active"`
			History []map[string]any `json:"history"`
			Polling bool             `json:"polling"`
			Error   string           `json:"last_poll_error"`
			Audio   any              `json:"audio"`
			Host    any              `json:"host"`
		}
		if json.Unmarshal(responses[id], &status) != nil {
			continue
		}
		polling = polling && status.Polling
		if status.Error != "" {
			errorsSeen = append(errorsSeen, names[id]+"："+status.Error)
		}
		if status.Active != nil && callPriority(status.Active) > callPriority(active) {
			status.Active["module_id"], status.Active["module_name"] = id, names[id]
			active, owner, audio, host = status.Active, id, status.Audio, status.Host
		}
		for _, item := range status.History {
			item["module_id"], item["module_name"] = id, names[id]
			history = append(history, item)
		}
	}
	sort.SliceStable(history, func(i, j int) bool {
		return recordTime(history[i], "started_at").After(recordTime(history[j], "started_at"))
	})
	if len(history) > 100 {
		history = history[:100]
	}
	c.mu.Lock()
	c.callOwner, c.callOwnerAt = owner, time.Now()
	c.mu.Unlock()
	go c.replayAudioHostAsync()
	writeJSON(w, 200, map[string]any{"active": active, "history": history, "polling": polling, "poll_interval_s": 3, "last_poll_error": strings.Join(errorsSeen, "；"), "audio": audio, "host": host})
}

func (c *fleetController) currentCallOwner() string {
	c.mu.Lock()
	owner, at := c.callOwner, c.callOwnerAt
	c.mu.Unlock()
	if time.Since(at) > callOwnerFresh {
		c.mergedCalls(discardResponse{})
		c.mu.Lock()
		owner = c.callOwner
		c.mu.Unlock()
	}
	if !c.hasWorker(owner) {
		return ""
	}
	return owner
}

// registerAudioHost tells every worker that the App plays call audio, and
// remembers it for workers that start later.
func (c *fleetController) registerAudioHost(w http.ResponseWriter, r *http.Request) {
	var body json.RawMessage
	if !decodeJSON(w, r, &body) {
		return
	}
	c.mu.Lock()
	c.audioHostBody = append([]byte{}, body...)
	c.audioHostSent = map[string]string{}
	c.mu.Unlock()
	c.replayAudioHost()
	w.Header().Set("Content-Type", "application/json")
	_, _ = w.Write(body)
}

type audioHostTarget struct {
	id, session string
	worker      fleetProcess
}

func (c *fleetController) replayAudioHostAsync() {
	if !c.audioHostReplayMu.TryLock() {
		return
	}
	defer c.audioHostReplayMu.Unlock()
	c.replayAudioHostLocked()
}

func (c *fleetController) replayAudioHost() {
	c.audioHostReplayMu.Lock()
	defer c.audioHostReplayMu.Unlock()
	c.replayAudioHostLocked()
}

func (c *fleetController) replayAudioHostLocked() {
	c.mu.Lock()
	body := append([]byte(nil), c.audioHostBody...)
	pending := []audioHostTarget{}
	if len(body) > 0 {
		if c.audioHostSent == nil {
			c.audioHostSent = map[string]string{}
		}
		for _, b := range c.registry.Bindings {
			session := c.workerSessions[b.ID]
			if w := c.workers[b.ID]; w != nil && c.audioHostSent[b.ID] != session {
				pending = append(pending, audioHostTarget{id: b.ID, session: session, worker: w})
			}
		}
	}
	c.mu.Unlock()
	for _, t := range pending {
		if code, _, err := t.worker.Request("POST", "/api/calls/audio/host/register", body); err == nil && code < 300 {
			c.mu.Lock()
			// Only mark sent if the worker did not restart with a new session
			// while the HTTP request was in flight.
			if c.workerSessions[t.id] == t.session {
				c.audioHostSent[t.id] = t.session
			}
			c.mu.Unlock()
		}
	}
}

// discardResponse lets mergedCalls refresh the call owner without a client.
type discardResponse struct{}

func (discardResponse) Header() http.Header         { return http.Header{} }
func (discardResponse) Write(b []byte) (int, error) { return len(b), nil }
func (discardResponse) WriteHeader(int)             {}
