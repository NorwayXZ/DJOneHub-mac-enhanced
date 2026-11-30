package main

import (
	"reflect"
	"testing"
)

func TestCarrierDNSFromCGCONTRDP(t *testing.T) {
	resp := "AT+CGCONTRDP=1\r\n+CGCONTRDP: 1,5,e-ideas,10.84.255.143,,165.21.83.88,165.21.100.88\r\n+CGCONTRDP: 1,5,e-ideas,2001:db8::1,,2001:4860:4860::8888\r\nOK"
	if got := parseCGCONTRDPDNS(resp); !reflect.DeepEqual(got, []string{"165.21.83.88:53", "165.21.100.88:53"}) {
		t.Fatal(got)
	}
	if got := parseCGCONTRDPDNS("+CGCONTRDP: 1,5,ims,10.1.1.1,,10.0.0.53,0.0.0.0\r\nOK"); got != nil {
		t.Fatal("private resolvers must be skipped:", got)
	}
}
