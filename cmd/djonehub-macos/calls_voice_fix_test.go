package main

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func withVoiceRouteTestHooks(t *testing.T, delay time.Duration, stopHook func(*app), ensureHook func(*app) error) {
	t.Helper()
	callVoiceStateMu.Lock()
	origDelay := callVoiceTeardownDelay
	origStop := testStopModuleVoiceRouteHook
	origEnsure := testEnsureModuleVoiceRouteHook
	callVoiceTeardownDelay = delay
	testStopModuleVoiceRouteHook = stopHook
	testEnsureModuleVoiceRouteHook = ensureHook
	callVoiceStateMu.Unlock()
	t.Cleanup(func() {
		callVoiceStateMu.Lock()
		callVoiceTeardownDelay = origDelay
		testStopModuleVoiceRouteHook = origStop
		testEnsureModuleVoiceRouteHook = origEnsure
		callVoiceStateMu.Unlock()
	})
}

func TestCallDelayedStopModuleVoiceRouteSkipsWhenNewCallActive(t *testing.T) {
	var stopCount atomic.Int32
	withVoiceRouteTestHooks(t, 60*time.Millisecond, func(_ *app) {
		stopCount.Add(1)
	}, func(_ *app) error {
		return nil
	})

	a := &app{swiftAudioHost: true}
	now := time.Now()

	// Call #1 becomes active.
	a.applyCallPoll([]parsedCall{{Index: 1, Direction: "outgoing", State: "active", Number: "+15550001"}}, now)
	// Call #1 ends -> schedules delayed teardown for generation 1.
	a.applyCallPoll(nil, now.Add(time.Second))
	// Call #2 starts within the teardown delay window -> generation bumps to 2.
	time.Sleep(15 * time.Millisecond)
	a.applyCallPoll([]parsedCall{{Index: 1, Direction: "incoming", State: "active", Number: "+15550002"}}, now.Add(1100*time.Millisecond))

	// Wait past Call #1's teardown delay.
	time.Sleep(120 * time.Millisecond)
	if got := stopCount.Load(); got != 0 {
		t.Fatalf("expected stale delayed stop to be skipped while Call #2 is active, got %d stops", got)
	}
}

func TestCallDelayedStopModuleVoiceRouteSkipsStaleGenerationAfterQuickSecondCall(t *testing.T) {
	var stopCount atomic.Int32
	withVoiceRouteTestHooks(t, 80*time.Millisecond, func(_ *app) {
		stopCount.Add(1)
	}, func(_ *app) error {
		return nil
	})

	a := &app{swiftAudioHost: true}
	now := time.Now()

	// Call #1 starts & ends (gen 1).
	a.applyCallPoll([]parsedCall{{Index: 1, Direction: "outgoing", State: "active", Number: "+15550001"}}, now)
	a.applyCallPoll(nil, now.Add(time.Second))

	// Call #2 starts & ends 20ms later (gen 2).
	time.Sleep(20 * time.Millisecond)
	a.applyCallPoll([]parsedCall{{Index: 2, Direction: "outgoing", State: "active", Number: "+15550002"}}, now.Add(1020*time.Millisecond))
	a.applyCallPoll(nil, now.Add(1040*time.Millisecond))

	// Wait past both timers. Only Call #2's timer should execute stop (count == 1).
	time.Sleep(180 * time.Millisecond)
	if got := stopCount.Load(); got != 1 {
		t.Fatalf("expected exactly 1 stop (for Call #2 generation), got %d", got)
	}
}

func TestCallDelayedStopModuleVoiceRouteFiresWhenIdle(t *testing.T) {
	stopCh := make(chan struct{}, 2)
	withVoiceRouteTestHooks(t, 40*time.Millisecond, func(_ *app) {
		stopCh <- struct{}{}
	}, func(_ *app) error {
		return nil
	})

	a := &app{swiftAudioHost: true}
	now := time.Now()
	a.applyCallPoll([]parsedCall{{Index: 1, Direction: "outgoing", State: "active", Number: "+15550001"}}, now)
	a.applyCallPoll(nil, now.Add(time.Second))

	select {
	case <-stopCh:
	case <-time.After(300 * time.Millisecond):
		t.Fatalf("expected delayed stop to fire when no new call arrived")
	}
}

func TestCallApplyPollAsyncVoiceRouteDoesNotStallAndIsRaceFree(t *testing.T) {
	ensureStarted := make(chan struct{}, 1)
	releaseEnsure := make(chan struct{})
	var ensureCalls atomic.Int32
	withVoiceRouteTestHooks(t, 40*time.Millisecond, func(_ *app) {}, func(_ *app) error {
		ensureCalls.Add(1)
		select {
		case ensureStarted <- struct{}{}:
		default:
		}
		<-releaseEnsure
		return nil
	})

	a := &app{swiftAudioHost: true, demo: true}
	now := time.Now()

	t0 := time.Now()
	a.applyCallPoll([]parsedCall{{Index: 1, Direction: "outgoing", State: "active", Number: "+15550001"}}, now)
	elapsed := time.Since(t0)
	if elapsed > 100*time.Millisecond {
		t.Fatalf("applyCallPoll stalled for %v; expected async route start", elapsed)
	}

	select {
	case <-ensureStarted:
	case <-time.After(300 * time.Millisecond):
		t.Fatalf("expected async ensureModuleVoiceRoute to start")
	}

	// Second active poll while first is still running must not pile up another goroutine.
	a.applyCallPoll([]parsedCall{{Index: 1, Direction: "outgoing", State: "active", Number: "+15550001"}}, now.Add(200*time.Millisecond))

	// Exercise concurrent audioHostRegister / audioRecord / audioHostConfig under -race.
	var wg sync.WaitGroup
	wg.Add(3)
	go func() {
		defer wg.Done()
		for i := 0; i < 20; i++ {
			req := httptest.NewRequest(http.MethodPost, "/api/calls/audio-host", strings.NewReader(`{"enabled":true}`))
			rec := httptest.NewRecorder()
			a.audioHostRegister(rec, req)
		}
	}()
	go func() {
		defer wg.Done()
		for i := 0; i < 20; i++ {
			req := httptest.NewRequest(http.MethodPost, "/api/calls/record", strings.NewReader(`{"action":"start"}`))
			rec := httptest.NewRecorder()
			a.audioRecord(rec, req)
		}
	}()
	go func() {
		defer wg.Done()
		for i := 0; i < 10; i++ {
			req := httptest.NewRequest(http.MethodGet, "/api/calls/status", nil)
			rec := httptest.NewRecorder()
			a.callStatus(rec, req)
		}
	}()
	wg.Wait()

	close(releaseEnsure)
	time.Sleep(30 * time.Millisecond)
	if got := ensureCalls.Load(); got != 1 {
		t.Fatalf("expected single-flight ensureModuleVoiceRoute call count=1, got %d", got)
	}
}
