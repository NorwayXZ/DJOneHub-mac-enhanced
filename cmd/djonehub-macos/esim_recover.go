package main

import (
	"context"
	"encoding/json"
	"log"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync/atomic"
	"time"
)

// After an eSIM switch the module restarts. Sometimes (seen with a XeSIM card
// in the DJI Baiwang module) it comes back registered with an active data
// context but its USB network link to the Mac stays down, so the proxy waits
// forever. One more module restart fixes it; do that automatically, once.
//
// In multi-module fleet mode, the supervisor replaces the worker process when
// AT+CFUN=1,1 changes the module's USB session ID. Persisting the switch time
// lets the new worker resume link recovery instead of losing the 100s timer.
const (
	switchLinkGrace  = 100 * time.Second
	switchLinkGiveUp = 4 * time.Minute
)

var pdpIPv4 = regexp.MustCompile(`\+CGPADDR:\s*1\s*,\s*"?(\d+\.\d+\.\d+\.\d+)`)

// switchGeneration lets only the latest switch's watch act, so switching
// twice in a row never restarts the module twice.
var switchGeneration atomic.Int64

type pendingESIMSwitchState struct {
	SwitchedAt time.Time `json:"switched_at"`
}

func pendingESIMSwitchPath() string {
	return moduleStatePath("esim-switch-pending.json")
}

func markPendingESIMSwitchRecovery() time.Time {
	now := time.Now().UTC()
	path := pendingESIMSwitchPath()
	if path == "" {
		return now
	}
	if b, err := json.Marshal(pendingESIMSwitchState{SwitchedAt: now}); err == nil {
		_ = os.MkdirAll(filepath.Dir(path), 0o700)
		_ = writeFileAtomicPrivate(path, b)
	}
	return now
}

func clearPendingESIMSwitchRecovery() {
	if path := pendingESIMSwitchPath(); path != "" {
		_ = os.Remove(path)
	}
}

func loadPendingESIMSwitchRecovery() (time.Time, bool) {
	path := pendingESIMSwitchPath()
	if path == "" {
		return time.Time{}, false
	}
	b, err := os.ReadFile(path)
	if err != nil {
		return time.Time{}, false
	}
	var st pendingESIMSwitchState
	if json.Unmarshal(b, &st) != nil || st.SwitchedAt.IsZero() {
		clearPendingESIMSwitchRecovery()
		return time.Time{}, false
	}
	if time.Since(st.SwitchedAt) >= switchLinkGiveUp {
		clearPendingESIMSwitchRecovery()
		return time.Time{}, false
	}
	return st.SwitchedAt, true
}

// resumePendingESIMSwitchRecovery picks up link recovery after a fleet worker
// restarts for the USB re-enumeration caused by an eSIM profile switch.
func (a *app) resumePendingESIMSwitchRecovery(ctx context.Context) {
	if a.demo || a.modem != nil {
		return
	}
	if switchedAt, ok := loadPendingESIMSwitchRecovery(); ok {
		log.Printf("eSIM switch: resuming link recovery watch from %s ago", time.Since(switchedAt).Round(time.Second))
		a.recoverLinkAfterSwitch(ctx, switchedAt)
	}
}

func (a *app) recoverLinkAfterSwitch(ctx context.Context, started time.Time) {
	if ctx == nil {
		ctx = context.Background()
	}
	if started.IsZero() {
		started = time.Now()
	}
	generation := switchGeneration.Add(1)
	for time.Since(started) < switchLinkGiveUp {
		select {
		case <-ctx.Done():
			return
		case <-time.After(5 * time.Second):
		}
		if switchGeneration.Load() != generation {
			return
		}
		if _, err := proxyInterface(); err == nil {
			clearPendingESIMSwitchRecovery()
			return // the Mac has the cellular link again
		}
		if time.Since(started) < switchLinkGrace {
			continue
		}
		reg, _ := a.runATCommand("AT+CEREG?", 3*time.Second)
		addr, _ := a.runATCommand("AT+CGPADDR=1", 3*time.Second)
		registered := strings.Contains(reg, ",1") || strings.Contains(reg, ",5")
		m := pdpIPv4.FindStringSubmatch(addr)
		if !registered || m == nil || m[1] == "0.0.0.0" {
			continue // still registering or attaching: keep waiting
		}
		if !a.tryModuleOperation() {
			continue
		}
		// Clear the persisted marker before rebooting so the restarted worker
		// only performs this one-time recovery once.
		clearPendingESIMSwitchRecovery()
		log.Printf("eSIM switch: module is online but the Mac link stayed down; restarting the module once more")
		_, _ = a.runATCommand("AT+CFUN=1,1", 3*time.Second)
		if a.modem == nil {
			a.markUSBATDetached("eSIM switch link recovery reboot")
		}
		a.moduleOperationMu.Unlock()
		return
	}
	clearPendingESIMSwitchRecovery()
}
