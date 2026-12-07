//go:build !windows

package main

import (
	"context"
	"net"
	"os/exec"
	"strings"
	"sync"
	"time"
)

const (
	macNetIfCacheTTL    = 500 * time.Millisecond
	macRouteCacheTTL    = 4 * time.Second
	macRouteCmdTimeout  = 2 * time.Second
)

// interfaceMediaStatusFn is registered on Darwin+CGo to read SIOCGIFMEDIA
// directly via ioctl without spawning ifconfig.
var interfaceMediaStatusFn func(name string) (string, bool)

var macNetCache = struct {
	sync.Mutex
	ifaces        []macNetInterface
	ifacesExpires time.Time
	route         macDefaultRoute
	routeExpires  time.Time
}{}

func invalidateMacNetCache() {
	macNetCache.Lock()
	macNetCache.ifacesExpires = time.Time{}
	macNetCache.routeExpires = time.Time{}
	macNetCache.Unlock()
}

func discoverMacNetworkInterfaces() []macNetInterface {
	now := time.Now()
	macNetCache.Lock()
	if now.Before(macNetCache.ifacesExpires) {
		out := append([]macNetInterface(nil), macNetCache.ifaces...)
		macNetCache.Unlock()
		return out
	}
	macNetCache.Unlock()

	sysIfaces, err := net.Interfaces()
	if err != nil {
		return nil
	}
	interfaces := make([]macNetInterface, 0, len(sysIfaces))
	for _, ifi := range sysIfaces {
		name := ifi.Name
		if name == "" || strings.HasPrefix(name, "lo") || strings.HasPrefix(name, "utun") {
			continue
		}
		item := macNetInterface{
			Name:   name,
			Status: "unknown",
			MAC:    ifi.HardwareAddr.String(),
			Kind:   classifyMacInterfaceName(name),
		}
		if addrs, err := ifi.Addrs(); err == nil {
			for _, addr := range addrs {
				var ip net.IP
				switch v := addr.(type) {
				case *net.IPNet:
					ip = v.IP
				case *net.IPAddr:
					ip = v.IP
				}
				if v4 := ip.To4(); v4 != nil {
					item.IPv4 = v4.String()
					break
				}
			}
		}
		if fn := interfaceMediaStatusFn; fn != nil {
			if st, ok := fn(name); ok {
				item.Status = st
			}
		}
		if item.Status == "unknown" {
			if ifi.Flags&net.FlagUp != 0 && ifi.Flags&net.FlagRunning != 0 && item.IPv4 != "" {
				item.Status = "active"
			} else if ifi.Flags&net.FlagUp == 0 {
				item.Status = "inactive"
			}
		}
		interfaces = append(interfaces, item)
	}

	macNetCache.Lock()
	macNetCache.ifaces = append([]macNetInterface(nil), interfaces...)
	macNetCache.ifacesExpires = time.Now().Add(macNetIfCacheTTL)
	macNetCache.Unlock()
	return interfaces
}

func discoverMacDefaultRoute() macDefaultRoute {
	now := time.Now()
	macNetCache.Lock()
	if now.Before(macNetCache.routeExpires) {
		r := macNetCache.route
		macNetCache.Unlock()
		return r
	}
	macNetCache.Unlock()

	ctx, cancel := context.WithTimeout(context.Background(), macRouteCmdTimeout)
	defer cancel()
	out, err := exec.CommandContext(ctx, "route", "-n", "get", "default").Output()
	var route macDefaultRoute
	if err == nil {
		for _, line := range strings.Split(string(out), "\n") {
			line = strings.TrimSpace(line)
			if strings.HasPrefix(line, "gateway:") {
				route.Gateway = strings.TrimSpace(strings.TrimPrefix(line, "gateway:"))
			}
			if strings.HasPrefix(line, "interface:") {
				route.Interface = strings.TrimSpace(strings.TrimPrefix(line, "interface:"))
			}
		}
	}

	ttl := macRouteCacheTTL
	if route.Interface == "" {
		ttl = time.Second
	}
	macNetCache.Lock()
	macNetCache.route = route
	macNetCache.routeExpires = time.Now().Add(ttl)
	macNetCache.Unlock()
	return route
}
