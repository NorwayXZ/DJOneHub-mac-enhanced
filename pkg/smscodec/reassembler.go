package smscodec

import (
	"fmt"
	"sort"
	"strings"
	"sync"
	"time"
)

type Fragment struct {
	Ref     int
	Total   int
	Seq     int
	Content string
	Time    time.Time
}

type Reassembler struct {
	mu    sync.Mutex
	cache map[string][]Fragment
}

func NewReassembler() *Reassembler {
	return &Reassembler{cache: make(map[string][]Fragment)}
}

const defaultFragmentTTL = 15 * time.Minute

func (r *Reassembler) Add(sender string, concat ConcatInfo, content string) (complete bool, fullContent string) {
	if !concat.IsConcat {
		return true, content
	}
	if concat.Total <= 0 || concat.Seq <= 0 || concat.Seq > concat.Total {
		return false, ""
	}

	r.mu.Lock()
	defer r.mu.Unlock()

	now := time.Now()
	cutoff := now.Add(-defaultFragmentTTL)
	key := fmt.Sprintf("%s_%d", sender, concat.Ref)
	existing := r.cache[key]
	// Drop stale fragments and fragments from an unrelated Total count (8-bit GSM Ref wraparound).
	fragments := existing[:0]
	for _, f := range existing {
		if f.Total != concat.Total {
			continue
		}
		if !f.Time.IsZero() && !f.Time.After(cutoff) {
			continue
		}
		fragments = append(fragments, f)
	}
	for _, f := range fragments {
		if f.Seq == concat.Seq {
			r.cache[key] = fragments
			return false, ""
		}
	}
	fragments = append(fragments, Fragment{
		Ref:     concat.Ref,
		Total:   concat.Total,
		Seq:     concat.Seq,
		Content: content,
		Time:    now,
	})
	r.cache[key] = fragments

	if len(fragments) != concat.Total {
		return false, ""
	}

	sort.Slice(fragments, func(i, j int) bool { return fragments[i].Seq < fragments[j].Seq })
	var full strings.Builder
	for _, f := range fragments {
		full.WriteString(f.Content)
	}
	delete(r.cache, key)
	return true, full.String()
}

func (r *Reassembler) Cleanup(ttl time.Duration) {
	r.mu.Lock()
	defer r.mu.Unlock()

	cutoff := time.Now().Add(-ttl)
	for key, fragments := range r.cache {
		var latest time.Time
		for _, f := range fragments {
			if f.Time.After(latest) {
				latest = f.Time
			}
		}
		if latest.IsZero() || !latest.After(cutoff) {
			delete(r.cache, key)
		}
	}
}
