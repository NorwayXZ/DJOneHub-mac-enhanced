package main

import (
	"context"
	"crypto/rand"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"net"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

func parseCellularDNSServer(output string) (string, error) {
	for _, field := range strings.Fields(output) {
		ip := net.ParseIP(strings.Trim(field, "{},"))
		if ip != nil && ip.To4() != nil && ip.IsGlobalUnicast() && !ip.IsLoopback() && !ip.IsLinkLocalUnicast() {
			return net.JoinHostPort(ip.String(), "53"), nil
		}
	}
	return "", errors.New("模块尚未提供可用的 IPv4 DNS，请检查 USB DHCP")
}

// Carrier IPv6 resolvers from the module's DHCPv6 reply. On an IPv6-only
// bearer they answer with DNS64-synthesised addresses for IPv4-only sites.
func parseCellularDNSv6Servers(output string) []string {
	servers := []string{}
	for _, line := range strings.Split(output, "\n") {
		if !strings.Contains(line, "DNS_SERVERS") {
			continue
		}
		if i := strings.Index(line, ":"); i >= 0 {
			line = line[i+1:]
		}
		for _, field := range strings.FieldsFunc(line, func(r rune) bool { return r == ',' || r == ' ' || r == '\t' }) {
			ip := net.ParseIP(field)
			if ip != nil && ip.To4() == nil && ip.IsGlobalUnicast() {
				servers = append(servers, net.JoinHostPort(ip.String(), "53"))
			}
		}
	}
	return servers
}

// Public resolvers raced alongside the module's DHCP resolver. The module's
// resolver occasionally stalls for seconds; asking all at once (every socket
// still bound to the cellular interface) removes that stall from each new
// hostname instead of waiting for a timeout before falling back.
//
// They are Chinese resolvers, so they are only used with a mainland SIM. A
// foreign (roaming) SIM exits through its home carrier, and a site's DNS leak
// test would otherwise pair that foreign IP with AliDNS or DNSPod; it uses the
// carrier's own resolvers only.
var cellularPublicDNS = []string{"223.5.5.5:53", "119.29.29.29:53"}

const (
	simHomeUnknown int32 = iota
	simHomeMainland
	simHomeForeign
)

var (
	cellularSIMHome   atomic.Int32
	cellularSIMMu     sync.Mutex
	cellularLastIMSI  string
	cellularLastICCID string
)

// invalidateCellularDNSMetaFn is registered by platform DNS discovery (e.g.
// proxy_dns_unix.go) to drop cached per-interface DHCP DNS server lookups.
var invalidateCellularDNSMetaFn func()

func invalidateCellularDNSMetaCache() {
	if fn := invalidateCellularDNSMetaFn; fn != nil {
		fn()
	}
}

// noteSIMIMSI records whether the SIM is a mainland one (MCC 460). Until an
// IMSI has been read the carrier-only policy applies. Any SIM change clears
// stale carrier DNS servers and cached DNS answers so a foreign SIM never
// inherits a previous SIM's resolvers.
func noteSIMIMSI(imsi string) {
	imsi = strings.TrimSpace(imsi)
	if len(imsi) < 3 {
		return
	}
	home := simHomeForeign
	if strings.HasPrefix(imsi, "460") {
		home = simHomeMainland
	}
	cellularSIMMu.Lock()
	imsiChanged := cellularLastIMSI != imsi
	cellularLastIMSI = imsi
	homeChanged := cellularSIMHome.Swap(home) != home
	cellularSIMMu.Unlock()
	if imsiChanged || homeChanged {
		cellularCarrierDNS.Store([]string(nil))
		clearCellularDNSCache()
		invalidateCellularDNSMetaCache()
	}
}

// noteSIMICCID clears stale carrier DNS and cached answers when the active
// SIM card's ICCID changes (e.g. physical swap or eSIM profile switch).
func noteSIMICCID(iccid string) {
	iccid = strings.TrimSpace(iccid)
	if iccid == "" {
		return
	}
	cellularSIMMu.Lock()
	changed := cellularLastICCID != "" && cellularLastICCID != iccid
	cellularLastICCID = iccid
	cellularSIMMu.Unlock()
	if changed {
		cellularCarrierDNS.Store([]string(nil))
		clearCellularDNSCache()
		invalidateCellularDNSMetaCache()
	}
}

// cellularCarrierDNS holds the carrier's own resolvers from the data
// session (AT+CGCONTRDP). The module's DHCP resolver is a LAN address, which a
// per-app network filter on the Mac (Little Snitch, Proxifier and the like)
// can block for this app alone; the carrier's are public, so lookups still
// work, still over the cellular interface and still with the carrier.
var cellularCarrierDNS atomic.Value // []string

func parseCGCONTRDPDNS(resp string) []string {
	var servers []string
	for _, line := range strings.Split(resp, "\n") {
		if !strings.Contains(line, "+CGCONTRDP:") {
			continue
		}
		fields := strings.Split(strings.TrimSpace(line[strings.Index(line, ":")+1:]), ",")
		// cid,bearer,apn,local_addr[.mask],gw,dns1,dns2,...
		for i := 5; i < len(fields) && i <= 6; i++ {
			ip := net.ParseIP(strings.Trim(strings.TrimSpace(fields[i]), `"`))
			if ip != nil && ip.To4() != nil && ip.IsGlobalUnicast() && !ip.IsPrivate() {
				servers = append(servers, net.JoinHostPort(ip.String(), "53"))
			}
		}
	}
	return servers
}

func cellularDNSServers(ctx context.Context, iface string) []string {
	servers := []string{}
	seen := map[string]bool{}
	add := func(s string) {
		if s != "" && !seen[s] {
			seen[s] = true
			servers = append(servers, s)
		}
	}
	if server, err := cellularDNSServer(ctx, iface); err == nil {
		add(server)
	}
	if carrier, ok := cellularCarrierDNS.Load().([]string); ok {
		for _, s := range carrier {
			add(s)
		}
	}
	if cellularHasIPv6(iface) {
		for _, s := range cellularDNSv6Servers(ctx, iface) {
			add(s)
		}
	}
	if cellularSIMHome.Load() == simHomeMainland {
		for _, s := range cellularPublicDNS {
			add(s)
		}
	}
	return servers
}

const (
	cellularDNSTimeout    = 5 * time.Second
	cellularDNSCacheTTL   = time.Minute
	cellularDNSCacheLimit = 1024

	dnsTypeA     uint16 = 1
	dnsTypeAAAA  uint16 = 28
	dnsClassIN   uint16 = 1
	dnsFlagQR    uint16 = 1 << 15
	dnsFlagTC    uint16 = 1 << 9
	dnsFlagRD    uint16 = 1 << 8
	dnsRcodeOK          = 0
	dnsRcodeNX          = 3
)

var (
	errDNSNXDomain = errors.New("dns nxdomain")
	dnsIDFallback  atomic.Uint32
)

type cellularDNSDialFunc func(ctx context.Context, network, address string) (net.Conn, error)

type cellularDNSEntry struct {
	ips     []net.IP
	expires time.Time
}

var cellularDNSCache = struct {
	sync.Mutex
	entries map[string]cellularDNSEntry
}{entries: map[string]cellularDNSEntry{}}

func clearCellularDNSCache() {
	cellularDNSCache.Lock()
	cellularDNSCache.entries = map[string]cellularDNSEntry{}
	cellularDNSCache.Unlock()
}

func cachedCellularIPs(key string, now time.Time) []net.IP {
	cellularDNSCache.Lock()
	defer cellularDNSCache.Unlock()
	if entry, ok := cellularDNSCache.entries[key]; ok && now.Before(entry.expires) {
		return entry.ips
	}
	return nil
}

func storeCellularIPs(key string, ips []net.IP, now time.Time) {
	cellularDNSCache.Lock()
	defer cellularDNSCache.Unlock()
	if len(cellularDNSCache.entries) >= cellularDNSCacheLimit {
		for k, entry := range cellularDNSCache.entries {
			if !now.Before(entry.expires) {
				delete(cellularDNSCache.entries, k)
			}
		}
		if len(cellularDNSCache.entries) >= cellularDNSCacheLimit {
			cellularDNSCache.entries = map[string]cellularDNSEntry{}
		}
	}
	cellularDNSCache.entries[key] = cellularDNSEntry{ips: ips, expires: now.Add(cellularDNSCacheTTL)}
}

func nextDNSQueryID() uint16 {
	var b [2]byte
	if _, err := rand.Read(b[:]); err == nil {
		return binary.BigEndian.Uint16(b[:])
	}
	return uint16(dnsIDFallback.Add(1))
}

// encodeDNSName encodes a hostname in RFC 1035 wire format without applying
// any local search domains or /etc/hosts lookups.
func encodeDNSName(host string) ([]byte, error) {
	host = strings.TrimSuffix(strings.TrimSpace(host), ".")
	if host == "" || len(host) > 253 {
		return nil, errors.New("invalid dns hostname")
	}
	labels := strings.Split(host, ".")
	buf := make([]byte, 0, len(host)+2)
	for _, label := range labels {
		if len(label) == 0 || len(label) > 63 {
			return nil, errors.New("invalid dns label")
		}
		buf = append(buf, byte(len(label)))
		buf = append(buf, label...)
	}
	buf = append(buf, 0)
	return buf, nil
}

func buildDNSQuery(id uint16, host string, qtype uint16) ([]byte, error) {
	qname, err := encodeDNSName(host)
	if err != nil {
		return nil, err
	}
	pkt := make([]byte, 12+len(qname)+4)
	binary.BigEndian.PutUint16(pkt[0:2], id)
	binary.BigEndian.PutUint16(pkt[2:4], dnsFlagRD)
	binary.BigEndian.PutUint16(pkt[4:6], 1) // QDCOUNT = 1
	copy(pkt[12:], qname)
	off := 12 + len(qname)
	binary.BigEndian.PutUint16(pkt[off:off+2], qtype)
	binary.BigEndian.PutUint16(pkt[off+2:off+4], dnsClassIN)
	return pkt, nil
}

func skipDNSName(msg []byte, offset int) (int, error) {
	for steps := 0; steps < 128; steps++ {
		if offset >= len(msg) {
			return 0, errors.New("truncated dns name")
		}
		b := msg[offset]
		if b == 0 {
			return offset + 1, nil
		}
		if b&0xC0 == 0xC0 {
			if offset+1 >= len(msg) {
				return 0, errors.New("truncated dns pointer")
			}
			ptr := int(binary.BigEndian.Uint16(msg[offset:offset+2]) & 0x3FFF)
			if ptr >= len(msg) {
				return 0, errors.New("invalid dns pointer")
			}
			return offset + 2, nil
		}
		if b&0xC0 != 0 {
			return 0, errors.New("unsupported dns label type")
		}
		next := offset + 1 + int(b)
		if next > len(msg) {
			return 0, errors.New("truncated dns label")
		}
		offset = next
	}
	return 0, errors.New("dns name too long")
}

func parseDNSResponse(resp []byte, expectedID uint16, wantType uint16) (ips []net.IP, truncated bool, rcode int, err error) {
	if len(resp) < 12 {
		return nil, false, 0, errors.New("short dns response")
	}
	if binary.BigEndian.Uint16(resp[0:2]) != expectedID {
		return nil, false, 0, errors.New("dns transaction id mismatch")
	}
	flags := binary.BigEndian.Uint16(resp[2:4])
	if flags&dnsFlagQR == 0 {
		return nil, false, 0, errors.New("dns packet is not a response")
	}
	truncated = flags&dnsFlagTC != 0
	rcode = int(flags & 0x000F)
	if rcode == dnsRcodeNX {
		return nil, truncated, rcode, errDNSNXDomain
	}
	if rcode != dnsRcodeOK {
		return nil, truncated, rcode, fmt.Errorf("dns rcode %d", rcode)
	}
	qdCount := int(binary.BigEndian.Uint16(resp[4:6]))
	anCount := int(binary.BigEndian.Uint16(resp[6:8]))
	off := 12
	for i := 0; i < qdCount; i++ {
		off, err = skipDNSName(resp, off)
		if err != nil || off+4 > len(resp) {
			return nil, truncated, rcode, errors.New("malformed dns question")
		}
		off += 4
	}
	for i := 0; i < anCount; i++ {
		off, err = skipDNSName(resp, off)
		if err != nil || off+10 > len(resp) {
			return nil, truncated, rcode, errors.New("malformed dns answer")
		}
		rrType := binary.BigEndian.Uint16(resp[off : off+2])
		rrClass := binary.BigEndian.Uint16(resp[off+2 : off+4])
		rdLen := int(binary.BigEndian.Uint16(resp[off+8 : off+10]))
		off += 10
		if off+rdLen > len(resp) {
			return nil, truncated, rcode, errors.New("truncated dns rdata")
		}
		if rrClass == dnsClassIN {
			switch {
			case wantType == dnsTypeA && rrType == dnsTypeA && rdLen == net.IPv4len:
				ip := make(net.IP, net.IPv4len)
				copy(ip, resp[off:off+net.IPv4len])
				ips = append(ips, ip)
			case wantType == dnsTypeAAAA && rrType == dnsTypeAAAA && rdLen == net.IPv6len:
				ip := make(net.IP, net.IPv6len)
				copy(ip, resp[off:off+net.IPv6len])
				ips = append(ips, ip)
			}
		}
		off += rdLen
	}
	return ips, truncated, rcode, nil
}

func dnsConnDeadline(ctx context.Context) time.Time {
	if d, ok := ctx.Deadline(); ok {
		return d
	}
	return time.Now().Add(cellularDNSTimeout)
}

func queryDNSRecordTCP(ctx context.Context, dial cellularDNSDialFunc, proto, server string, query []byte, id uint16, qtype uint16) ([]net.IP, error) {
	conn, err := dial(ctx, proto, server)
	if err != nil {
		return nil, err
	}
	defer conn.Close()
	_ = conn.SetDeadline(dnsConnDeadline(ctx))
	framed := make([]byte, 2+len(query))
	binary.BigEndian.PutUint16(framed[:2], uint16(len(query)))
	copy(framed[2:], query)
	if _, err := conn.Write(framed); err != nil {
		return nil, err
	}
	var lenBuf [2]byte
	if _, err := io.ReadFull(conn, lenBuf[:]); err != nil {
		return nil, err
	}
	msgLen := int(binary.BigEndian.Uint16(lenBuf[:]))
	if msgLen < 12 {
		return nil, errors.New("short tcp dns response")
	}
	resp := make([]byte, msgLen)
	if _, err := io.ReadFull(conn, resp); err != nil {
		return nil, err
	}
	ips, _, _, err := parseDNSResponse(resp, id, qtype)
	return ips, err
}

func queryDNSRecord(ctx context.Context, dial cellularDNSDialFunc, server, host string, qtype uint16) ([]net.IP, error) {
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	id := nextDNSQueryID()
	query, err := buildDNSQuery(id, host, qtype)
	if err != nil {
		return nil, err
	}
	family := "4"
	if h, _, splitErr := net.SplitHostPort(server); splitErr == nil {
		if parsed := net.ParseIP(h); parsed != nil && parsed.To4() == nil {
			family = "6"
		}
	}
	conn, err := dial(ctx, "udp"+family, server)
	if err != nil {
		return nil, err
	}
	_ = conn.SetDeadline(dnsConnDeadline(ctx))
	_, writeErr := conn.Write(query)
	var respBuf [4096]byte
	var n int
	var readErr error
	if writeErr == nil {
		n, readErr = conn.Read(respBuf[:])
	}
	_ = conn.Close()
	if writeErr != nil {
		return nil, writeErr
	}
	if readErr != nil {
		return nil, readErr
	}
	ips, truncated, _, parseErr := parseDNSResponse(respBuf[:n], id, qtype)
	if truncated {
		return queryDNSRecordTCP(ctx, dial, "tcp"+family, server, query, id, qtype)
	}
	return ips, parseErr
}

// lookupCellularServer queries a DNS server directly over wire-protocol
// UDP/TCP (without touching host /etc/resolv.conf search domains or /etc/hosts).
func lookupCellularServer(ctx context.Context, dial cellularDNSDialFunc, server, host string, withIPv6 bool) ([]net.IP, error) {
	if !withIPv6 {
		ips, err := queryDNSRecord(ctx, dial, server, host, dnsTypeA)
		return sortIPv4First(ips), err
	}
	type res struct {
		ips []net.IP
		err error
	}
	ch := make(chan res, 2)
	go func() {
		ips, err := queryDNSRecord(ctx, dial, server, host, dnsTypeA)
		ch <- res{ips, err}
	}()
	go func() {
		ips, err := queryDNSRecord(ctx, dial, server, host, dnsTypeAAAA)
		ch <- res{ips, err}
	}()
	var combined []net.IP
	var firstErr error
	for range 2 {
		r := <-ch
		if r.err == nil {
			combined = append(combined, r.ips...)
		} else if firstErr == nil {
			firstErr = r.err
		}
	}
	if len(combined) > 0 {
		return sortIPv4First(combined), nil
	}
	if firstErr != nil {
		return nil, firstErr
	}
	return nil, errors.New("no address for " + host)
}

// resolveCellularIPs returns A and, when the module provides IPv6, AAAA
// records, IPv4 first. Every query leaves directly through the cellular
// interface via wire-protocol DNS without reading /etc/resolv.conf or /etc/hosts.
func resolveCellularIPs(ctx context.Context, iface, host string) ([]net.IP, error) {
	if ip := net.ParseIP(host); ip != nil {
		return []net.IP{ip}, nil
	}
	withIPv6 := cellularHasIPv6(iface)
	network := "ip4"
	if withIPv6 {
		network = "ip"
	}
	key := iface + "|" + network + "|" + strings.ToLower(host)
	if ips := cachedCellularIPs(key, time.Now()); ips != nil {
		return ips, nil
	}
	servers := cellularDNSServers(ctx, iface)
	if len(servers) == 0 {
		logQuietly("cellular-dns", "cellular DNS: no resolver for %s", iface)
		return nil, errors.New("模块尚未提供运营商 DNS，请稍后重试；不会改用宽带或国内公共 DNS")
	}
	dial := func(ctx context.Context, network, address string) (net.Conn, error) {
		return boundInterfaceDial(ctx, iface, network, address)
	}
	ips, err := raceCellularDNSServers(ctx, dial, servers, host, withIPv6)
	if err != nil {
		logQuietly("cellular-dns", "cellular DNS failed on %s via %v: %v", iface, servers, err)
		return nil, err
	}
	storeCellularIPs(key, ips, time.Now())
	return ips, nil
}

func raceCellularDNSServers(ctx context.Context, dial cellularDNSDialFunc, servers []string, host string, withIPv6 bool) ([]net.IP, error) {
	ctx, cancel := context.WithTimeout(ctx, cellularDNSTimeout)
	defer cancel()
	type answer struct {
		ips []net.IP
		err error
	}
	answers := make(chan answer, len(servers))
	for _, server := range servers {
		go func(server string) {
			ips, err := lookupCellularServer(ctx, dial, server, host, withIPv6)
			answers <- answer{ips, err}
		}(server)
	}
	failures := []string{}
	for range servers {
		a := <-answers
		if a.err == nil && len(a.ips) > 0 {
			return a.ips, nil
		}
		if a.err != nil {
			failures = append(failures, a.err.Error())
		}
	}
	if len(failures) == 0 {
		return nil, errors.New("no address for " + host)
	}
	return nil, errors.New("cellular DNS failed: " + strings.Join(failures, "; "))
}

func sortIPv4First(ips []net.IP) []net.IP {
	sorted := make([]net.IP, 0, len(ips))
	for _, ip := range ips {
		if ip.To4() != nil {
			sorted = append(sorted, ip)
		}
	}
	for _, ip := range ips {
		if ip.To4() == nil {
			sorted = append(sorted, ip)
		}
	}
	return sorted
}

// refreshCarrierDNS reads the carrier's resolvers while registered, every few
// minutes and right after the data session changes.
func (a *app) refreshCarrierDNS() {
	if a.usbAT == nil || time.Since(a.lastCarrierDNS) < 3*time.Minute {
		return
	}
	resp, err := a.usbAT.Command("AT+CGCONTRDP=1", 3*time.Second)
	if err != nil {
		return
	}
	a.lastCarrierDNS = time.Now()
	// Always store the parsed list (even when empty) so stale resolvers from a
	// previous SIM or data session are cleared immediately.
	cellularCarrierDNS.Store(parseCGCONTRDPDNS(resp))
}
