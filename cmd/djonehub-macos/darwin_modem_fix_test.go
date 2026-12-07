//go:build darwin && cgo

package main

import (
	"testing"
	"time"
)

func TestModuleLibusbTimeoutNeverZeroOrNegative(t *testing.T) {
	if ms, ok := libusbTimeoutMS(0); ok || ms != 0 {
		t.Fatalf("libusbTimeoutMS(0) = (%d, %v), want (0, false)", ms, ok)
	}
	if ms, ok := libusbTimeoutMS(-5 * time.Millisecond); ok || ms != 0 {
		t.Fatalf("libusbTimeoutMS(-5ms) = (%d, %v), want (0, false)", ms, ok)
	}
	if ms, ok := libusbTimeoutMS(100 * time.Microsecond); !ok || ms != 1 {
		t.Fatalf("libusbTimeoutMS(100us) = (%d, %v), want (1, true)", ms, ok)
	}
	if ms, ok := libusbTimeoutMS(900 * time.Millisecond); !ok || ms != 900 {
		t.Fatalf("libusbTimeoutMS(900ms) = (%d, %v), want (900, true)", ms, ok)
	}
}

func TestFleetDiscoverDevicesDirectIOKitFast(t *testing.T) {
	start := time.Now()
	_, err := discoverFleetDevices()
	if err != nil {
		t.Fatalf("discoverFleetDevices() error = %v", err)
	}
	if elapsed := time.Since(start); elapsed > 2*time.Second {
		t.Fatalf("discoverFleetDevices() took %s, expected fast direct CGo/net.Interfaces scan", elapsed)
	}
}
