// Package protocol defines the Cod3Tool signaling + relay wire protocol.
//
// Transport: WebSocket (WSS over HTTPS). Every signaling message is a single
// JSON document of the shape:
//
//	{ "type": <MessageKind>, "deviceId": <string>, "payload": <object> }
//
// The payload is a tagged union: the object carries exactly one key whose name
// matches the message kind, holding the per-kind body. For example a pairing
// request is:
//
//	{
//	  "type": "pairingRequest",
//	  "deviceId": "phone-1",
//	  "payload": { "pairingRequest": { "phoneId": "phone-1", "code": "123456" } }
//	}
//
// The relay data plane is a *separate* WebSocket (`/relay?token=...`) that
// bridges raw binary frames between the phone and the agent. The frames carry
// the SSH/SFTP/PTY stream, which is end-to-end encrypted, so the relay never
// sees plaintext.
package protocol

// MessageKind is the discriminator for every wire message.
type MessageKind string

const (
	// Pairing
	KindPairingRequest  MessageKind = "pairingRequest"  // phone -> server: pair me with this code
	KindPairingResponse MessageKind = "pairingResponse" // server -> phone: result + token
	KindPairingCode     MessageKind = "pairingCode"     // agent -> server: offer a 6-digit code
	KindPairingStatus   MessageKind = "pairingStatus"   // server -> agent: a phone requested my code / final result
	KindPairingDecision MessageKind = "pairingDecision" // agent -> server: user approved / rejected

	// Lifecycle / status
	KindRegister     MessageKind = "register"     // agent -> server: announce this computer
	KindRegisterAck  MessageKind = "registerAck"  // server -> agent: registered
	KindStatus       MessageKind = "status"       // server -> phone: computer online/offline
	KindHeartbeat    MessageKind = "heartbeat"    // agent -> server: keepalive
	KindHeartbeatAck MessageKind = "heartbeatAck" // server -> agent
	KindDisconnect   MessageKind = "disconnect"   // either -> server: intentional close

	// Relay
	KindRelayReady  MessageKind = "relayReady"  // server -> both: peer connected
	KindRelayClosed MessageKind = "relayClosed" // server -> either: peer left

	// Errors
	KindError MessageKind = "error"
)

// Message is a single wire message.
type Message struct {
	Type     MessageKind `json:"type"`
	DeviceID string      `json:"deviceId"`
	Payload  Payload     `json:"payload"`
}

// Payload is the tagged union body. It is encoded as an object with a single
// key matching the message kind.
type Payload struct {
	PairingRequest  *PairingRequest  `json:"pairingRequest,omitempty"`
	PairingResponse *PairingResponse `json:"pairingResponse,omitempty"`
	PairingCode     *PairingCode     `json:"pairingCode,omitempty"`
	PairingStatus   *PairingStatus   `json:"pairingStatus,omitempty"`
	PairingDecision *PairingDecision `json:"pairingDecision,omitempty"`
	Register        *Register        `json:"register,omitempty"`
	RegisterAck     *RegisterAck     `json:"registerAck,omitempty"`
	Status          *Status          `json:"status,omitempty"`
	Error           *ErrorPayload    `json:"error,omitempty"`
}

// PairingRequest: phone -> server.
type PairingRequest struct {
	PhoneID string `json:"phoneId"`
	Code    string `json:"code"`
}

// PairingResponse: server -> phone.
type PairingResponse struct {
	OK               bool    `json:"ok"`
	PairingToken     string  `json:"pairingToken,omitempty"`
	ComputerDeviceID string  `json:"computerDeviceId,omitempty"`
	Reason           string  `json:"reason,omitempty"`
}

// PairingCode: agent -> server.
type PairingCode struct {
	Code       string `json:"code"`
	TTLSeconds int    `json:"ttlSeconds"`
}

// PairingStatus: server -> agent.
type PairingStatus struct {
	Code         string `json:"code"`
	PhoneID      string `json:"phoneId"`
	Action       string `json:"action"` // requested | approved | rejected
	PairingToken string `json:"pairingToken,omitempty"` // present on approved
}

const (
	ActionRequested = "requested"
	ActionApproved  = "approved"
	ActionRejected  = "rejected"
)

// PairingDecision: agent -> server (the user's allow/reject choice).
type PairingDecision struct {
	Code    string `json:"code"`
	PhoneID string `json:"phoneId"`
	Action  string `json:"action"` // approved | rejected
}

// Register: agent -> server.
type Register struct {
	Name    string `json:"name"`
	OS      string `json:"os"`
	Version string `json:"version"`
}

// RegisterAck: server -> agent.
type RegisterAck struct {
	DeviceID string `json:"deviceId"`
}

// Status: server -> phone.
type Status struct {
	ComputerDeviceID string `json:"computerDeviceId"`
	Online           bool   `json:"online"`
	Name             string `json:"name,omitempty"`
}

// ErrorPayload: server -> client.
type ErrorPayload struct {
	Code    int    `json:"code"`
	Message string `json:"message"`
}
