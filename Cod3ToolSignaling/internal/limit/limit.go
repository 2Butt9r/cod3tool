// Package limit implements per-client-IP rate limiting for pairing attempts.
//
// The real client IP is taken from the connection's remote address, which the
// frpc -> server hop has already translated via Proxy Protocol v2 (handled in
// the server layer). If a real IP is unavailable, a global (single-bucket)
// limiter is used instead of the frpc's IP, to avoid letting a single frpc
// hide many phones behind one address.
package limit

import (
	"sync"
	"time"
)

// Limiter tracks per-key attempt counts with a sliding window.
type Limiter struct {
	mu     sync.Mutex
	window time.Duration
	bucket map[string]*entry
	global *entry
}

type entry struct {
	count int
	reset time.Time
}

// New creates a limiter with the given window and max attempts per key.
func New(window time.Duration) *Limiter {
	return &Limiter{
		window: window,
		bucket: map[string]*entry{},
		global: &entry{},
	}
}

// Allow records an attempt for key and reports whether it is within the limit.
// If key is empty, the global bucket is used.
func (l *Limiter) Allow(key string, max int) bool {
	l.mu.Lock()
	defer l.mu.Unlock()
	now := time.Now()
	e := l.global
	if key != "" {
		e, _ = l.bucket[key]
		if e == nil {
			e = &entry{}
			l.bucket[key] = e
		}
	}
	if now.After(e.reset) {
		e.count = 0
		e.reset = now.Add(l.window)
	}
	e.count++
	return e.count <= max
}
