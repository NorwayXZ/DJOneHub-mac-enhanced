//go:build !windows

package main

import (
	"context"
	"errors"
	"os/exec"
	"sync"
	"time"
)

const (
	cellularDNSMetaHitTTL  = 5 * time.Second
	cellularDNSMetaMissTTL = 2 * time.Second
	ipconfigCmdTimeout     = 2 * time.Second
)

type cachedDNSv4 struct {
	server  string
	err     error
	expires time.Time
}

type cachedDNSv6 struct {
	servers []string
	expires time.Time
}

var cellularDNSMetaCache = struct {
	sync.Mutex
	v4 map[string]cachedDNSv4
	v6 map[string]cachedDNSv6
}{
	v4: map[string]cachedDNSv4{},
	v6: map[string]cachedDNSv6{},
}

func init() {
	invalidateCellularDNSMetaFn = func() {
		cellularDNSMetaCache.Lock()
		cellularDNSMetaCache.v4 = map[string]cachedDNSv4{}
		cellularDNSMetaCache.v6 = map[string]cachedDNSv6{}
		cellularDNSMetaCache.Unlock()
	}
}

func cellularDNSServer(ctx context.Context, iface string) (string, error) {
	now := time.Now()
	cellularDNSMetaCache.Lock()
	if c, ok := cellularDNSMetaCache.v4[iface]; ok && now.Before(c.expires) {
		cellularDNSMetaCache.Unlock()
		return c.server, c.err
	}
	cellularDNSMetaCache.Unlock()

	cmdCtx, cancel := context.WithTimeout(ctx, ipconfigCmdTimeout)
	defer cancel()
	out, err := exec.CommandContext(cmdCtx, "/usr/sbin/ipconfig", "getoption", iface, "domain_name_server").Output()
	var server string
	if err != nil {
		err = errors.New("未能读取模块 DHCP DNS；不会回退到宽带 DNS")
	} else {
		server, err = parseCellularDNSServer(string(out))
	}
	ttl := cellularDNSMetaHitTTL
	if err != nil {
		ttl = cellularDNSMetaMissTTL
	}
	cellularDNSMetaCache.Lock()
	cellularDNSMetaCache.v4[iface] = cachedDNSv4{server: server, err: err, expires: time.Now().Add(ttl)}
	cellularDNSMetaCache.Unlock()
	return server, err
}

func cellularDNSv6Servers(ctx context.Context, iface string) []string {
	now := time.Now()
	cellularDNSMetaCache.Lock()
	if c, ok := cellularDNSMetaCache.v6[iface]; ok && now.Before(c.expires) {
		out := append([]string(nil), c.servers...)
		cellularDNSMetaCache.Unlock()
		return out
	}
	cellularDNSMetaCache.Unlock()

	cmdCtx, cancel := context.WithTimeout(ctx, ipconfigCmdTimeout)
	defer cancel()
	out, err := exec.CommandContext(cmdCtx, "/usr/sbin/ipconfig", "getv6packet", iface).Output()
	var servers []string
	if err == nil {
		servers = parseCellularDNSv6Servers(string(out))
	}
	ttl := cellularDNSMetaHitTTL
	if len(servers) == 0 {
		ttl = cellularDNSMetaMissTTL
	}
	cellularDNSMetaCache.Lock()
	cellularDNSMetaCache.v6[iface] = cachedDNSv6{servers: append([]string(nil), servers...), expires: time.Now().Add(ttl)}
	cellularDNSMetaCache.Unlock()
	return servers
}
