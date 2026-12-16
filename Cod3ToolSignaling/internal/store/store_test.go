package store

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestRegisterAndOnline(t *testing.T) {
	s, err := New("")
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	s.Register("dev1", "My PC", "windows", "1.0.0", 1)

	d := s.Device("dev1")
	if d == nil {
		t.Fatal("Device(dev1) = nil, want registered device")
	}
	if !d.Online {
		t.Error("newly registered device should be online")
	}
	if d.Name != "My PC" {
		t.Errorf("Name = %q, want %q", d.Name, "My PC")
	}

	s.SetOnline("dev1", false)
	if d = s.Device("dev1"); d == nil {
		t.Fatal("Device(dev1) = nil after SetOnline")
	}
	if d.Online {
		t.Error("device should be offline after SetOnline(id, false)")
	}

	devs := s.Devices()
	found := false
	for _, dev := range devs {
		if dev.ID == "dev1" {
			found = true
		}
	}
	if !found {
		t.Errorf("Devices() should contain dev1, got %v", devs)
	}
}

func TestOfferLookupCode(t *testing.T) {
	s, err := New("")
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	s.OfferCode("123456", "agent1", 5*time.Minute)

	c := s.LookupCode("123456")
	if c == nil {
		t.Fatal("LookupCode(123456) = nil, want pending code")
	}
	if c.AgentID != "agent1" {
		t.Errorf("AgentID = %q, want %q", c.AgentID, "agent1")
	}

	if got := s.LookupCode("123456"); got == nil {
		t.Fatal("second LookupCode(123456) = nil")
	} else if got.Attempts != 2 {
		t.Errorf("Attempts = %d, want 2", got.Attempts)
	}

	if got := s.LookupCode("000000"); got != nil {
		t.Errorf("LookupCode(000000) = %v, want nil", got)
	}

	s.InvalidateCode("123456")
	if got := s.LookupCode("123456"); got != nil {
		t.Errorf("LookupCode(123456) after InvalidateCode = %v, want nil", got)
	}
}

func TestCodeExpiry(t *testing.T) {
	s, err := New("")
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	s.OfferCode("654321", "agent1", 10*time.Millisecond)
	time.Sleep(30 * time.Millisecond)
	if got := s.LookupCode("654321"); got != nil {
		t.Errorf("LookupCode after expiry = %v, want nil", got)
	}
}

func TestTokenLifecycle(t *testing.T) {
	s, err := New("")
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	tok := s.IssueToken("phone1", "agent1", time.Hour)
	if tok == "" {
		t.Fatal("IssueToken returned empty token")
	}

	pt := s.LookupToken(tok)
	if pt == nil {
		t.Fatal("LookupToken(tok) = nil, want token")
	}
	if pt.PhoneID != "phone1" || pt.AgentID != "agent1" {
		t.Errorf("token = (%q, %q), want (phone1, agent1)", pt.PhoneID, pt.AgentID)
	}

	// Re-issuing for the same phone+agent replaces the old token.
	old := tok
	tok2 := s.IssueToken("phone1", "agent1", time.Hour)
	if tok2 == old {
		t.Error("re-issued token should be different from the old one")
	}
	if got := s.LookupToken(old); got != nil {
		t.Errorf("LookupToken(old) after re-issue = %v, want nil", got)
	}
	if got := s.LookupToken(tok2); got == nil {
		t.Error("LookupToken(new) = nil, want token")
	}

	s.RemoveToken(tok2)
	if got := s.LookupToken(tok2); got != nil {
		t.Errorf("LookupToken after RemoveToken = %v, want nil", got)
	}
}

func TestTokenExpiry(t *testing.T) {
	s, err := New("")
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	tok := s.IssueToken("phone1", "agent1", 10*time.Millisecond)
	time.Sleep(30 * time.Millisecond)
	if got := s.LookupToken(tok); got != nil {
		t.Errorf("LookupToken after expiry = %v, want nil", got)
	}
}

func TestRemoveDevice(t *testing.T) {
	s, err := New("")
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	s.Register("dev1", "My PC", "windows", "1.0.0", 1)
	s.RemoveDevice("dev1")
	if got := s.Device("dev1"); got != nil {
		t.Errorf("Device(dev1) after RemoveDevice = %v, want nil", got)
	}
}

func TestPhonePairings(t *testing.T) {
	s, err := New("")
	if err != nil {
		t.Fatalf("New: %v", err)
	}

	// IssueToken adds the agent to the phone's roster.
	tok := s.IssueToken("phone1", "agent1", time.Hour)
	if got := s.ListPairingsForPhone("phone1"); len(got) != 1 || got[0] != "agent1" {
		t.Fatalf("ListPairingsForPhone(phone1) = %v, want [agent1]", got)
	}
	if !s.PairingExists("phone1", "agent1") {
		t.Error("PairingExists(phone1, agent1) = false, want true")
	}
	if got := s.PhonesPairedWith("agent1"); len(got) != 1 || got[0] != "phone1" {
		t.Errorf("PhonesPairedWith(agent1) = %v, want [phone1]", got)
	}

	// Re-issuing is idempotent for the roster.
	s.IssueToken("phone1", "agent1", time.Hour)
	if got := s.ListPairingsForPhone("phone1"); len(got) != 1 {
		t.Errorf("roster after re-issue = %v, want exactly [agent1]", got)
	}

	// A second computer appears in the same roster.
	s.IssueToken("phone1", "agent2", time.Hour)
	if got := s.ListPairingsForPhone("phone1"); len(got) != 2 {
		t.Errorf("roster after second pairing = %v, want 2 entries", got)
	}
	// A different phone has its own empty roster.
	if got := s.ListPairingsForPhone("phone2"); len(got) != 0 {
		t.Errorf("roster for phone2 = %v, want empty", got)
	}

	// RemovePairing drops the token and the roster entry.
	if got := s.RemovePairing("phone1", "agent1"); !got {
		t.Fatal("RemovePairing(phone1, agent1) = false, want true")
	}
	if got := s.LookupToken(tok); got != nil {
		t.Errorf("LookupToken after RemovePairing = %v, want nil", got)
	}
	if s.PairingExists("phone1", "agent1") {
		t.Error("PairingExists after RemovePairing = true, want false")
	}
	if got := s.ListPairingsForPhone("phone1"); len(got) != 1 || got[0] != "agent2" {
		t.Errorf("roster after RemovePairing = %v, want [agent2]", got)
	}
	if got := s.RemovePairing("phone1", "agent1"); got {
		t.Error("second RemovePairing(phone1, agent1) = true, want false")
	}
	if got := s.RemovePairing("phoneX", "agentY"); got {
		t.Error("RemovePairing for unknown pair = true, want false")
	}
}

func TestPairingsPersistence(t *testing.T) {
	path := filepath.Join(t.TempDir(), "devices.json")

	s1, err := New(path)
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	s1.IssueToken("phone1", "agent1", time.Hour)
	s1.IssueToken("phone1", "agent2", time.Hour)

	s2, err := New(path)
	if err != nil {
		t.Fatalf("New (reload): %v", err)
	}
	got := s2.ListPairingsForPhone("phone1")
	if len(got) != 2 {
		t.Fatalf("roster after reload = %v, want 2 entries", got)
	}
	if !s2.PairingExists("phone1", "agent1") || !s2.PairingExists("phone1", "agent2") {
		t.Error("reloaded roster missing entries")
	}
	if got := s2.PhonesPairedWith("agent2"); len(got) != 1 || got[0] != "phone1" {
		t.Errorf("PhonesPairedWith after reload = %v, want [phone1]", got)
	}

	// Removals persist too.
	if !s2.RemovePairing("phone1", "agent1") {
		t.Fatal("RemovePairing after reload = false, want true")
	}
	s3, err := New(path)
	if err != nil {
		t.Fatalf("New (reload 2): %v", err)
	}
	if got := s3.ListPairingsForPhone("phone1"); len(got) != 1 || got[0] != "agent2" {
		t.Errorf("roster after remove+reload = %v, want [agent2]", got)
	}
}

func TestPersistenceRoundTrip(t *testing.T) {
	path := filepath.Join(t.TempDir(), "devices.json")

	s1, err := New(path)
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	s1.Register("dev1", "PC One", "windows", "1.0.0", 1)
	s1.Register("dev2", "PC Two", "windows", "1.0.0", 1)
	if err := s1.Save(); err != nil {
		t.Fatalf("Save: %v", err)
	}

	s2, err := New(path)
	if err != nil {
		t.Fatalf("New (reload): %v", err)
	}
	devs := s2.Devices()
	if len(devs) != 2 {
		t.Fatalf("Devices() after reload has %d devices, want 2", len(devs))
	}
	for _, id := range []string{"dev1", "dev2"} {
		d := s2.Device(id)
		if d == nil {
			t.Errorf("Device(%s) after reload = nil", id)
			continue
		}
		if d.Online {
			t.Errorf("Device(%s).Online after reload = true, want false", id)
		}
	}
}

// TestPersistenceContainsNoSensitiveFields verifies the backend security
// boundary: the persisted device registry only stores benign device metadata
// (ID, name, OS, version, public host key, online status, last seen). It must
// never contain passwords, private keys, secrets, or file contents. The
// whitelist also guards against a future field silently leaking sensitive
// data — adding a new persisted field requires updating this test on purpose.
func TestPersistenceContainsNoSensitiveFields(t *testing.T) {
	path := filepath.Join(t.TempDir(), "devices.json")

	s, err := New(path)
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	s.Register("dev1", "My PC", "windows", "1.0.0", 1)
	s.SetHostKey("dev1", "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITestPublicKey agent")
	if err := s.Save(); err != nil {
		t.Fatalf("Save: %v", err)
	}

	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("ReadFile: %v", err)
	}

	var devices []map[string]any
	if err := json.Unmarshal(data, &devices); err != nil {
		t.Fatalf("unmarshal persisted registry: %v", err)
	}
	if len(devices) != 1 {
		t.Fatalf("persisted %d devices, want 1", len(devices))
	}

	allowed := map[string]bool{
		"id": true, "name": true, "os": true, "version": true,
		"hostKey": true, "online": true, "lastSeen": true,
		"protocolVersion": true,
	}
	for k := range devices[0] {
		if !allowed[k] {
			t.Errorf("persisted field %q is not in the allowed set; the backend must not store sensitive data", k)
		}
	}

	lower := strings.ToLower(string(data))
	for _, sensitive := range []string{"password", "privatekey", "private_key", "secret", "filecontent", "file_content"} {
		if strings.Contains(lower, sensitive) {
			t.Errorf("persisted registry contains sensitive field %q", sensitive)
		}
	}
}
