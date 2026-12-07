//go:build darwin && cgo

package main

/*
#cgo LDFLAGS: -framework IOKit -framework CoreFoundation
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <net/if.h>
#include <net/if_media.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <unistd.h>
static int proxyDJIInterface(const char *name) {
 io_service_t entry = IOServiceGetMatchingService(kIOMainPortDefault, IOBSDNameMatching(kIOMainPortDefault, 0, name));
 if (!entry) return 0;
 CFTypeRef v = IORegistryEntrySearchCFProperty(entry, kIOServicePlane, CFSTR("idVendor"), kCFAllocatorDefault, kIORegistryIterateParents | kIORegistryIterateRecursively);
 CFTypeRef p = IORegistryEntrySearchCFProperty(entry, kIOServicePlane, CFSTR("idProduct"), kCFAllocatorDefault, kIORegistryIterateParents | kIORegistryIterateRecursively);
 int vendor = 0, product = 0;
 if (v && CFGetTypeID(v) == CFNumberGetTypeID()) CFNumberGetValue((CFNumberRef)v, kCFNumberIntType, &vendor);
 if (p && CFGetTypeID(p) == CFNumberGetTypeID()) CFNumberGetValue((CFNumberRef)p, kCFNumberIntType, &product);
 if (v) CFRelease(v); if (p) CFRelease(p); IOObjectRelease(entry);
 return (vendor == 0x2ca3 && product == 0x4006) || (vendor == 0x2c7c && product == 0x0125);
}
static int djonehubIfaceMediaStatus(const char *name) {
 int fd = socket(AF_INET, SOCK_DGRAM, 0);
 if (fd < 0) return -1;
 struct ifmediareq ifmr;
 memset(&ifmr, 0, sizeof(ifmr));
 strlcpy(ifmr.ifm_name, name, sizeof(ifmr.ifm_name));
 int rc = ioctl(fd, SIOCGIFMEDIA, &ifmr);
 close(fd);
 if (rc < 0 || !(ifmr.ifm_status & IFM_AVALID)) return -1;
 return (ifmr.ifm_status & IFM_ACTIVE) ? 1 : 0;
}
*/
import "C"

import (
	"context"
	"errors"
	"net"
	"strings"
	"sync"
	"syscall"
	"time"
	"unsafe"
)

const proxyIfaceCacheTTL = 2 * time.Second

var proxyIfaceCache = struct {
	sync.Mutex
	iface   string
	expires time.Time
}{}

func invalidateProxyInterfaceCache() {
	proxyIfaceCache.Lock()
	proxyIfaceCache.iface = ""
	proxyIfaceCache.expires = time.Time{}
	proxyIfaceCache.Unlock()
}

func init() {
	interfaceMediaStatusFn = func(name string) (string, bool) {
		cname := C.CString(name)
		rc := C.djonehubIfaceMediaStatus(cname)
		C.free(unsafe.Pointer(cname))
		switch rc {
		case 1:
			return "active", true
		case 0:
			return "inactive", true
		default:
			return "", false
		}
	}
	invalidateProxyNetCachesFn = func() {
		invalidateProxyInterfaceCache()
		invalidateMacNetCache()
	}
}

func proxyInterface() (string, error) {
	now := time.Now()
	proxyIfaceCache.Lock()
	if proxyIfaceCache.iface != "" && now.Before(proxyIfaceCache.expires) {
		iface := proxyIfaceCache.iface
		proxyIfaceCache.Unlock()
		return iface, nil
	}
	proxyIfaceCache.Unlock()

	var found string
	for _, item := range discoverMacNetworkInterfaces() {
		if item.Status != "active" || net.ParseIP(item.IPv4).To4() == nil {
			continue
		}
		if scopedUSBSession != 0 && fleetSessionForInterface(item.Name) != scopedUSBSession {
			continue
		}
		name := C.CString(item.Name)
		valid := C.proxyDJIInterface(name) != 0
		C.free(unsafe.Pointer(name))
		if valid {
			if found != "" {
				if scopedUSBSession != 0 {
					return "", errors.New("所选模块存在多个可用 IPv4 网卡，无法确定出口")
				}
				return "", errors.New("检测到多个模块，请在设置中启用多模块模式")
			}
			found = item.Name
		}
	}
	if found == "" {
		// A scoped worker exists only while its module is on USB, so the
		// module is there and only its network adapter is not ready.
		if scopedUSBSession != 0 {
			return "", errors.New("模块已连接，但它的网卡还没有给电脑分配地址，正在自动恢复（必要时自动重启模块），约 3～4 分钟，恢复后代理会自动开启")
		}
		return "", errors.New("未找到模块的蜂窝网卡，请检查模块是否已连接并完成上网初始化")
	}
	route := discoverMacDefaultRoute()
	if route.Interface == "" || route.Interface == found {
		return "", errors.New("需要宽带或 Wi-Fi 作为 Mac 的默认网络，蜂窝只给代理使用")
	}
	proxyIfaceCache.Lock()
	proxyIfaceCache.iface = found
	proxyIfaceCache.expires = time.Now().Add(proxyIfaceCacheTTL)
	proxyIfaceCache.Unlock()
	return found, nil
}

func boundProxyDial(ctx context.Context, iface, address string) (net.Conn, error) {
	network := "tcp4"
	if host, _, err := net.SplitHostPort(address); err == nil && net.ParseIP(host).To4() == nil {
		network = "tcp6"
	}
	return boundInterfaceDial(ctx, iface, network, address)
}

// localCellularIPv6 is the source address the kernel picks for IPv6 over
// iface, which is the IPv6 exit (carriers do not NAT IPv6). Connecting a UDP
// socket sends nothing.
func localCellularIPv6(iface string) string {
	c, err := boundInterfaceDial(context.Background(), iface, "udp6", "[2400:3200::1]:53")
	if err != nil {
		return ""
	}
	defer c.Close()
	if addr, ok := c.LocalAddr().(*net.UDPAddr); ok && isPublicIPv6(addr.IP) {
		return addr.IP.String()
	}
	return ""
}

// cellularHasIPv6 reports whether the module handed this Mac a global IPv6
// address (SLAAC from the carrier prefix), i.e. the bearer carries IPv6.
func cellularHasIPv6(iface string) bool {
	i, err := net.InterfaceByName(iface)
	if err != nil {
		return false
	}
	addrs, err := i.Addrs()
	if err != nil {
		return false
	}
	for _, addr := range addrs {
		if n, ok := addr.(*net.IPNet); ok && isPublicIPv6(n.IP) {
			return true
		}
	}
	return false
}
func boundInterfaceDial(ctx context.Context, iface, network, address string) (net.Conn, error) {
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	current, err := proxyInterface()
	if err != nil || current != iface {
		invalidateProxyNetCaches()
		return nil, errors.New("蜂窝网卡已变化或宽带默认网络不可用")
	}
	i, err := net.InterfaceByName(iface)
	if err != nil {
		invalidateProxyNetCaches()
		return nil, err
	}
	noteCellularActivity()
	d := net.Dialer{Control: func(network, _ string, raw syscall.RawConn) error {
		var bindErr error
		err := raw.Control(func(fd uintptr) {
			if strings.HasSuffix(network, "6") {
				bindErr = syscall.SetsockoptInt(int(fd), syscall.IPPROTO_IPV6, syscall.IPV6_BOUND_IF, i.Index)
				return
			}
			bindErr = syscall.SetsockoptInt(int(fd), syscall.IPPROTO_IP, syscall.IP_BOUND_IF, i.Index)
		})
		if err != nil {
			return err
		}
		return bindErr
	}}
	conn, err := d.DialContext(ctx, network, address)
	if err != nil && ctx.Err() == nil {
		invalidateProxyNetCaches()
	}
	return conn, err
}
