// Package store holds the signaling server's state: registered devices,
// pending pairing codes, issued pairing tokens, and per-IP rate limiting.
//
// Persistence: the device registry is saved to a JSON file so a restart of the
// server (or the home computer) restores the paired state. Pairing codes and
// tokens are ephemeral and intentionally NOT persisted.
package store

import (
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"sync"
	"time"
)

// Device is a registered computer (agent). Phones are tracked only through
// the pairing tokens they hold; the phone's own host list lives on the phone.
type Device struct {
	ID       string    `json:"id"`
	Name     string    `json:"name"`
	OS       string    `json:"os"`
	Version  string    `json:"version"`
	Online   bool      `json:"online"`
	LastSeen time.Time `json:"lastSeen"`
}

// PairingCode is a pending 6-digit code offered by an agent.
type PairingCode struct {
	Code     string
	AgentID  string
	Expires  time.Time
	Attempts int
}

// PairingToken binds a phone to an agent.
type PairingToken struct {
	Token      string
	PhoneID    string
	AgentID    string
	Expires    time.Time
	RelayOpen  bool // true while a relay channel is open for this token
}

// Store is the thread-safe state container.
type Store struct {
	mu        sync.Mutex
	devices   map[string]*Device
	codes     map[string]*PairingCode // code -> pending pairing code
	tokens    map[string]*PairingToken // token -> pairing token
	tokenByPA map[string]*PairingToken // phoneID|agentID -> token
	path      string
}

// New creates a store, loading persisted devices from path (if it exists).
func New(path string) (*Store, error) {
	s := &Store{
		devices:   map[string]*Device{},
		codes:     map[string]*PairingCode{},
		tokens:    map[string]*PairingToken{},
		tokenByPA: map[string]*PairingToken{},
		path:      path,
	}
	if path != "" {
		if err := s.load(); err != nil {
			return nil, err
		}
	}
	return s, nil
}

// load reads the device registry from disk.
func (s *Store) load() error {
	data, err := os.ReadFile(s.path)
	if err != nil {
		if os.IsNotExist(err) {
			return nil
		}
		return err
	}
	var devices []Device
	if err := json.Unmarshal(data, &devices); err != nil {
		return fmt.Errorf("parse device registry: %w", err)
	}
	for i := range devices {
		d := devices[i]
		d.Online = false // nothing is online after a restart
		s.devices[d.ID] = &d
	}
	return nil
}

// Save persists the device registry to disk.
func (s *Store) Save() error {
	if s.path == "" {
		return nil
	}
	s.mu.Lock()
	devs := make([]Device, 0, len(s.devices))
	for _, d := range s.devices {
		devs = append(devs, *d)
	}
	s.mu.Unlock()

	data, err := json.MarshalIndent(devs, "", "  ")
	if err != nil {
		return err
	}
	if dir := filepath.Dir(s.path); dir != "" && dir != "." {
		if err := os.MkdirAll(dir, 0o755); err != nil {
			return err
		}
	}
	tmp := s.path + ".tmp"
	if err := os.WriteFile(tmp, data, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, s.path)
}

// Register upserts a device and marks it online.
func (s *Store) Register(id, name, os, version string) *Device {
	s.mu.Lock()
	defer s.mu.Unlock()
	d, ok := s.devices[id]
	if !ok {
		d = &Device{ID: id}
		s.devices[id] = d
	}
	d.Name = name
	d.OS = os
	d.Version = version
	d.Online = true
	d.LastSeen = time.Now()
	return d
}

// SetOnline marks a device online/offline and updates lastSeen.
func (s *Store) SetOnline(id string, online bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if d, ok := s.devices[id]; ok {
		d.Online = online
		if online {
			d.LastSeen = time.Now()
		}
	}
}

// Device returns a copy of a device, or nil.
func (s *Store) Device(id string) *Device {
	s.mu.Lock()
	defer s.mu.Unlock()
	if d, ok := s.devices[id]; ok {
		c := *d
		return &c
	}
	return nil
}

// Devices returns all devices.
func (s *Store) Devices() []Device {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := make([]Device, 0, len(s.devices))
	for _, d := range s.devices {
		out = append(out, *d)
	}
	return out
}

// RemoveDevice deletes a device (unpair).
func (s *Store) RemoveDevice(id string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	delete(s.devices, id)
}

// OfferCode registers a pending pairing code for an agent.
func (s *Store) OfferCode(code, agentID string, ttl time.Duration) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.codes[code] = &PairingCode{
		Code:    code,
		AgentID: agentID,
		Expires: time.Now().Add(ttl),
	}
}

// LookupCode finds a pending, unexpired code.
func (s *Store) LookupCode(code string) *PairingCode {
	s.mu.Lock()
	defer s.mu.Unlock()
	c, ok := s.codes[code]
	if !ok {
		return nil
	}
	if time.Now().After(c.Expires) {
		delete(s.codes, code)
		return nil
	}
	c.Attempts++
	return c
}

// InvalidateCode removes a pending code (after decision or expiry).
func (s *Store) InvalidateCode(code string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	delete(s.codes, code)
}

// IssueToken creates a pairing token binding phone to agent.
func (s *Store) IssueToken(phoneID, agentID string, ttl time.Duration) string {
	tok := randomToken(32)
	s.mu.Lock()
	defer s.mu.Unlock()
	// Replace any existing token for the same phone+agent pair.
	if old, ok := s.tokenByPA[phoneID+"|"+agentID]; ok {
		delete(s.tokens, old.Token)
	}
	pt := &PairingToken{
		Token:   tok,
		PhoneID: phoneID,
		AgentID: agentID,
		Expires: time.Now().Add(ttl),
	}
	s.tokens[tok] = pt
	s.tokenByPA[phoneID+"|"+agentID] = pt
	return tok
}

// LookupToken finds a valid pairing token.
func (s *Store) LookupToken(token string) *PairingToken {
	s.mu.Lock()
	defer s.mu.Unlock()
	pt, ok := s.tokens[token]
	if !ok {
		return nil
	}
	if time.Now().After(pt.Expires) {
		delete(s.tokens, token)
		return nil
	}
	return pt
}

// SetRelayOpen marks a token's relay channel open/closed.
func (s *Store) SetRelayOpen(token string, open bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if pt, ok := s.tokens[token]; ok {
		pt.RelayOpen = open
	}
}

// RemoveToken deletes a pairing token (unpair).
func (s *Store) RemoveToken(token string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if pt, ok := s.tokens[token]; ok {
		delete(s.tokens, token)
		delete(s.tokenByPA, pt.PhoneID+"|"+pt.AgentID)
	}
}

// randomToken returns a base64url-encoded random string.
func randomToken(n int) string {
	b := make([]byte, n)
	if _, err := rand.Read(b); err != nil {
		// crypto/rand should never fail; fall back to a time-based value.
		return fmt.Sprintf("%x", time.Now().UnixNano())
	}
	return base64.RawURLEncoding.EncodeToString(b)
}
