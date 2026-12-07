package main

import "log"

func logKeepAwake(on bool) {
	if on {
		log.Printf("keeping the computer awake while the cellular proxy is on")
	} else {
		log.Printf("cellular proxy off, the computer may sleep again")
	}
}

// wantsAwake: keep the computer awake only while the proxy listener is active
// (do not block sleep when the cellular module is unplugged or disconnected).
func (p *cellularProxy) wantsAwake() bool {
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.listener != nil
}
