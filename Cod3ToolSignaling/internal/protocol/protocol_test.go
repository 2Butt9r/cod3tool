package protocol

import (
	"encoding/json"
	"testing"
)

// TestRosterUnbindKindsRoundTrip verifies the four roster/unbind message
// kinds marshal to the exact wire strings the phone and agent expect, and
// that a full JSON round-trip preserves all fields.
func TestRosterUnbindKindsRoundTrip(t *testing.T) {
	cases := []struct {
		kind    MessageKind
		want    string
		payload Payload
	}{
		{KindPhoneHello, "phoneHello", Payload{PhoneHello: &PhoneHello{PhoneID: "phone-1"}}},
		{KindUnbind, "unbind", Payload{Unbind: &Unbind{PhoneID: "phone-1", ComputerDeviceID: "agent-1"}}},
		{KindUnbindAck, "unbindAck", Payload{UnbindAck: &UnbindAck{OK: true, ComputerDeviceID: "agent-1"}}},
		{KindUnbindAck, "unbindAck", Payload{UnbindAck: &UnbindAck{OK: false, ComputerDeviceID: "agent-1", Reason: "not paired"}}},
		{KindUnbindNotification, "unbindNotification", Payload{UnbindNotification: &UnbindNotification{PhoneID: "phone-1", ComputerDeviceID: "agent-1"}}},
	}

	for _, tc := range cases {
		if string(tc.kind) != tc.want {
			t.Errorf("kind = %q, want %q", tc.kind, tc.want)
		}

		msg := Message{Type: tc.kind, DeviceID: "phone-1", Payload: tc.payload}
		data, err := json.Marshal(msg)
		if err != nil {
			t.Fatalf("marshal %s: %v", tc.want, err)
		}

		var got Message
		if err := json.Unmarshal(data, &got); err != nil {
			t.Fatalf("unmarshal %s: %v", tc.want, err)
		}
		if got.Type != tc.kind {
			t.Errorf("%s: Type = %q after round-trip, want %q", tc.want, got.Type, tc.kind)
		}
		if got.DeviceID != "phone-1" {
			t.Errorf("%s: DeviceID = %q after round-trip, want phone-1", tc.want, got.DeviceID)
		}

		switch tc.kind {
		case KindPhoneHello:
			if got.Payload.PhoneHello == nil || got.Payload.PhoneHello.PhoneID != "phone-1" {
				t.Errorf("%s: PhoneHello = %+v, want {phone-1}", tc.want, got.Payload.PhoneHello)
			}
		case KindUnbind:
			ub := got.Payload.Unbind
			if ub == nil || ub.PhoneID != "phone-1" || ub.ComputerDeviceID != "agent-1" {
				t.Errorf("%s: Unbind = %+v, want {phone-1 agent-1}", tc.want, ub)
			}
		case KindUnbindAck:
			ack := got.Payload.UnbindAck
			if ack == nil || ack.ComputerDeviceID != "agent-1" {
				t.Errorf("%s: UnbindAck = %+v, want ComputerDeviceID agent-1", tc.want, ack)
			}
			wantOK := tc.payload.UnbindAck.OK
			if ack.OK != wantOK {
				t.Errorf("%s: UnbindAck.OK = %v, want %v", tc.want, ack.OK, wantOK)
			}
			if gotReason := ack.Reason; (gotReason == "") != (tc.payload.UnbindAck.Reason == "") {
				t.Errorf("%s: UnbindAck.Reason presence mismatch: %q", tc.want, gotReason)
			}
		case KindUnbindNotification:
			nt := got.Payload.UnbindNotification
			if nt == nil || nt.PhoneID != "phone-1" || nt.ComputerDeviceID != "agent-1" {
				t.Errorf("%s: UnbindNotification = %+v, want {phone-1 agent-1}", tc.want, nt)
			}
		}
	}
}

// TestComputersPayloadRoundTrip verifies the per-phone roster payload shape.
func TestComputersPayloadRoundTrip(t *testing.T) {
	msg := Message{
		Type:     KindComputers,
		DeviceID: "phone-1",
		Payload: Payload{Computers: &ComputersPayload{Computers: []ComputerInfo{
			{DeviceID: "agent-1", Name: "Work PC", Online: true},
			{DeviceID: "agent-2", Name: "Home PC", Online: false},
		}}},
	}
	data, err := json.Marshal(msg)
	if err != nil {
		t.Fatalf("marshal: %v", err)
	}
	var got Message
	if err := json.Unmarshal(data, &got); err != nil {
		t.Fatalf("unmarshal: %v", err)
	}
	comps := got.Payload.Computers.Computers
	if len(comps) != 2 {
		t.Fatalf("round-trip returned %d computers, want 2", len(comps))
	}
	if !comps[0].Online || comps[1].Online {
		t.Errorf("online flags = (%v, %v), want (true, false)", comps[0].Online, comps[1].Online)
	}
	if comps[1].Name != "Home PC" {
		t.Errorf("Name = %q, want Home PC", comps[1].Name)
	}
}