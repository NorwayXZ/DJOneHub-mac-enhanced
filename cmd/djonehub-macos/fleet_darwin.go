//go:build darwin && cgo

package main

/*
#cgo LDFLAGS: -framework IOKit -framework CoreFoundation
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
static uint64_t fleetNumber(io_registry_entry_t e, CFStringRef key) {
 CFTypeRef v=IORegistryEntryCreateCFProperty(e,key,kCFAllocatorDefault,0);
 int64_t n=0;
 if(v){if(CFGetTypeID(v)==CFNumberGetTypeID()) CFNumberGetValue(v,kCFNumberSInt64Type,&n);CFRelease(v);}
 return (uint64_t)n;
}
static int fleetSupported(io_registry_entry_t e) {
 uint64_t v=fleetNumber(e,CFSTR("idVendor")),p=fleetNumber(e,CFSTR("idProduct"));
 return (v==0x2ca3&&p==0x4006)||(v==0x2c7c&&p==0x0125);
}
static uint64_t fleetInterfaceSession(const char *name) {
 io_registry_entry_t e=IOServiceGetMatchingService(kIOMainPortDefault,IOBSDNameMatching(kIOMainPortDefault,0,name));
 while(e){
  if(IOObjectConformsTo(e,"IOUSBHostDevice")){
   uint64_t s=fleetSupported(e)?fleetNumber(e,CFSTR("sessionID")):0;
   IOObjectRelease(e);return s;
  }
  io_registry_entry_t parent=0;
  kern_return_t result=IORegistryEntryGetParentEntry(e,kIOServicePlane,&parent);
  IOObjectRelease(e);e=(result==KERN_SUCCESS)?parent:0;
 }
 return 0;
}
static void fleetCopyCFString(io_registry_entry_t e, CFStringRef key, char *dst, size_t dstSize) {
 dst[0] = '\0';
 CFTypeRef v = IORegistryEntryCreateCFProperty(e, key, kCFAllocatorDefault, 0);
 if (!v) return;
 if (CFGetTypeID(v) == CFStringGetTypeID()) {
  if (!CFStringGetCString((CFStringRef)v, dst, (CFIndex)dstSize, kCFStringEncodingUTF8)) {
   dst[0] = '\0';
  }
 }
 CFRelease(v);
}
typedef struct {
 uint64_t session;
 uint32_t location;
 int vendor;
 int product_id;
 char serial[128];
 char product[128];
} FleetUSBDeviceC;
static int fleetInventoryDevices(FleetUSBDeviceC **outDevices) {
 *outDevices = NULL;
 io_iterator_t iterator = 0;
 if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iterator) != KERN_SUCCESS) {
  return -1;
 }
 int cap = 8;
 int count = 0;
 FleetUSBDeviceC *items = (FleetUSBDeviceC *)calloc((size_t)cap, sizeof(FleetUSBDeviceC));
 if (!items) {
  IOObjectRelease(iterator);
  return -1;
 }
 io_service_t e;
 while ((e = IOIteratorNext(iterator))) {
  if (fleetSupported(e)) {
   if (count >= cap) {
    int nextCap = cap * 2;
    FleetUSBDeviceC *grown = (FleetUSBDeviceC *)realloc(items, (size_t)nextCap * sizeof(FleetUSBDeviceC));
    if (!grown) {
     IOObjectRelease(e);
     free(items);
     IOObjectRelease(iterator);
     return -1;
    }
    items = grown;
    cap = nextCap;
   }
   FleetUSBDeviceC *d = &items[count++];
   memset(d, 0, sizeof(*d));
   d->session = fleetNumber(e, CFSTR("sessionID"));
   d->location = (uint32_t)fleetNumber(e, CFSTR("locationID"));
   d->vendor = (int)fleetNumber(e, CFSTR("idVendor"));
   d->product_id = (int)fleetNumber(e, CFSTR("idProduct"));
   fleetCopyCFString(e, CFSTR("USB Serial Number"), d->serial, sizeof(d->serial));
   fleetCopyCFString(e, CFSTR("USB Product Name"), d->product, sizeof(d->product));
  }
  IOObjectRelease(e);
 }
 IOObjectRelease(iterator);
 if (count == 0) {
  free(items);
  return 0;
 }
 *outDevices = items;
 return count;
}
*/
import "C"

import (
	"errors"
	"net"
	"os"
	"strconv"
	"strings"
	"syscall"
	"unsafe"
)

func isCandidateUSBNetInterface(name string) bool {
	if name == "" {
		return false
	}
	for _, skip := range []string{"lo", "utun", "gif", "stf", "awdl", "llw", "anpi", "ap", "bridge"} {
		if strings.HasPrefix(name, skip) {
			return false
		}
	}
	return true
}

func discoverFleetDevices() ([]fleetDevice, error) {
	var raw *C.FleetUSBDeviceC
	count := int(C.fleetInventoryDevices(&raw))
	if count < 0 {
		return nil, errors.New("USB inventory unavailable")
	}
	if count == 0 {
		return []fleetDevice{}, nil
	}
	defer C.free(unsafe.Pointer(raw))
	slice := unsafe.Slice(raw, count)
	devices := make([]fleetDevice, count)
	for i, item := range slice {
		devices[i] = fleetDevice{
			Session:   strconv.FormatUint(uint64(item.session), 10),
			Location:  uint32(item.location),
			Serial:    C.GoString(&item.serial[0]),
			Product:   C.GoString(&item.product[0]),
			VendorID:  int(item.vendor),
			ProductID: int(item.product_id),
		}
	}
	if ifaces, err := net.Interfaces(); err == nil {
		for _, iface := range ifaces {
			if !isCandidateUSBNetInterface(iface.Name) {
				continue
			}
			session := fleetSessionForInterface(iface.Name)
			if session == 0 {
				continue
			}
			sessionStr := strconv.FormatUint(session, 10)
			for i := range devices {
				if devices[i].Session == sessionStr {
					devices[i].Interfaces = append(devices[i].Interfaces, iface.Name)
				}
			}
		}
	}
	return devices, nil
}
func fleetSessionForInterface(name string) uint64 {
	c := C.CString(name)
	defer C.free(unsafe.Pointer(c))
	return uint64(C.fleetInterfaceSession(c))
}

func lockFleetState(path string) (func(), error) {
	file, err := os.OpenFile(path, os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return nil, err
	}
	if err = syscall.Flock(int(file.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		file.Close()
		return nil, errors.New("another module supervisor owns this state directory")
	}
	return func() { _ = syscall.Flock(int(file.Fd()), syscall.LOCK_UN); file.Close() }, nil
}
