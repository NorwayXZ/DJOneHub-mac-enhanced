package main

import (
	"strings"
	"testing"
	"time"
)

func TestCGLARetriesABareModemError(t *testing.T) {
	saved := cglaRetryDelays
	cglaRetryDelays = []time.Duration{time.Millisecond, time.Millisecond}
	t.Cleanup(func() { cglaRetryDelays = saved })
	calls := 0
	ch := &usbATESIMChannel{channel: 2, command: func(cmd string, _ time.Duration) (string, error) {
		calls++
		if calls < 3 {
			return cmd + "\r\nERROR", nil
		}
		return cmd + "\r\n+CGLA: 4,\"9000\"\r\nOK", nil
	}}
	out, err := ch.Transmit([]byte{0x80, 0xE2, 0x91, 0x08, 0x01, 0xAA})
	if err != nil || calls != 3 || len(out) != 2 || out[0] != 0x90 {
		t.Fatalf("out=%X err=%v calls=%d", out, err, calls)
	}
}

func TestCGLAGivesUpAfterRetriesAndOnCMEError(t *testing.T) {
	saved := cglaRetryDelays
	cglaRetryDelays = []time.Duration{time.Millisecond}
	t.Cleanup(func() { cglaRetryDelays = saved })
	for reply, want := range map[string]int{"ERROR": 2, "+CME ERROR: 13": 1} {
		calls := 0
		ch := &usbATESIMChannel{channel: 2, command: func(cmd string, _ time.Duration) (string, error) {
			calls++
			return cmd + "\r\n" + reply, nil
		}}
		if _, err := ch.Transmit([]byte{0x80, 0xE2, 0x91, 0x08}); err == nil || !strings.Contains(err.Error(), "CGLA") || calls != want {
			t.Fatalf("%q: err=%v calls=%d", reply, err, calls)
		}
	}
}
