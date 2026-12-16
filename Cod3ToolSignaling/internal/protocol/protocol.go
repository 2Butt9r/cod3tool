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

	// Phone roster / unbind
	KindPhoneHello         MessageKind = "phoneHello"           // phone -> server: first msg, establish phone id
	KindUnbind             MessageKind = "unbind"               // phone -> server: remove a pairing
	KindUnbindAck          MessageKind = "unbindAck"            // server -> phone: unbind result
	KindUnbindNotification MessageKind = "unbindNotification"   // server -> agent: a phone unbound

	// Lifecycle / status
	KindRegister     MessageKind = "register"     // agent -> server: announce this computer
	KindRegisterAck  MessageKind = "registerAck"  // server -> agent: registered
	KindStatus       MessageKind = "status"       // server -> phone: computer online/offline
	KindComputers    MessageKind = "computers"    // server -> phone: roster of paired computers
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
	PhoneHello      *PhoneHello      `json:"phoneHello,omitempty"`
	Unbind          *Unbind          `json:"unbind,omitempty"`
	UnbindAck       *UnbindAck       `json:"unbindAck,omitempty"`
	UnbindNotification *UnbindNotification `json:"unbindNotification,omitempty"`
	Register        *Register        `json:"register,omitempty"`
	RegisterAck     *RegisterAck     `json:"registerAck,omitempty"`
	Status          *Status          `json:"status,omitempty"`
	Computers       *ComputersPayload `json:"computers,omitempty"`
	Error           *ErrorPayload    `json:"error,omitempty"`
}

// PairingRequest: phone -> server.
type PairingRequest struct {
	PhoneID string `json:"phoneId"`
	Code    string `json:"code"`
	// ProtocolVersion is the phone's wire protocol version (1 for now).
	// The server forwards it to the agent so the agent can reject
	// incompatible phones with a Chinese message (version check).
	ProtocolVersion int `json:"protocolVersion,omitempty"`
}

// PairingResponse: server -> phone.
type PairingResponse struct {
	OK               bool    `json:"ok"`
	PairingToken     string  `json:"pairingToken,omitempty"`
	ComputerDeviceID string  `json:"computerDeviceId,omitempty"`
	Reason           string  `json:"reason,omitempty"`
	// AgentProtocolVersion is the agent's wire protocol version so the
	// phone can check compatibility and show a Chinese message.
	AgentProtocolVersion int `json:"agentProtocolVersion,omitempty"`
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
	// PhoneProtocolVersion is the phone's wire protocol version, forwarded
	// from the pairingRequest so the agent can check compatibility.
	PhoneProtocolVersion int `json:"phoneProtocolVersion,omitempty"`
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
	// AgentProtocolVersion is the agent's wire protocol version, echoed
	// back to the phone in the pairingResponse.
	AgentProtocolVersion int `json:"agentProtocolVersion,omitempty"`
	// Reason is an optional human-readable (Chinese) rejection reason,
	// e.g. "手機端太舊，請更新 App". The server forwards it to the phone.
	Reason string `json:"reason,omitempty"`
}

// PhoneHello: phone -> server. First message on a phone's signaling socket;
// establishes the phone id so the server can answer with the per-phone roster.
type PhoneHello struct {
	PhoneID string `json:"phoneId"`
}

// Unbind: phone -> server. Remove the pairing between this phone and the
// given computer (token deleted, agent notified).
type Unbind struct {
	PhoneID          string `json:"phoneId"`
	ComputerDeviceID string `json:"computerDeviceId"`
}

// UnbindAck: server -> phone. Result of an unbind attempt.
type UnbindAck struct {
	OK               bool   `json:"ok"`
	ComputerDeviceID string `json:"computerDeviceId,omitempty"`
	Reason           string `json:"reason,omitempty"`
}

// UnbindNotification: server -> agent. A phone removed its pairing with this
// computer; the agent should drop the phone from its local device list.
type UnbindNotification struct {
	PhoneID          string `json:"phoneId"`
	ComputerDeviceID string `json:"computerDeviceId"`
}

// Register: agent -> server.
type Register struct {
	Name    string `json:"name"`
	OS      string `json:"os"`
	Version string `json:"version"`
	// HostKey is the agent's SSH host public key (OpenSSH format, e.g.
	// "ssh-ed25519 AAAA... agent"). The backend stores it so a phone can
	// verify it is pairing with the same computer whose key it saw in the QR
	// code. It is a PUBLIC key only — never a private key.
	HostKey string `json:"hostKey,omitempty"`
	// ProtocolVersion is the agent's wire protocol version (1 for now).
	// The server stores it and includes it in the phone's roster so the
	// phone can refuse to connect to an incompatible agent.
	ProtocolVersion int `json:"protocolVersion,omitempty"`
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

// ComputersPayload: server -> phone. The roster of computers the phone can
// see (all registered agents). Sent when a phone connects and whenever the
// roster changes.
type ComputersPayload struct {
	Computers []ComputerInfo `json:"computers"`
}

// ComputerInfo is one entry in the roster.
type ComputerInfo struct {
	DeviceID string `json:"deviceId"`
	Name     string `json:"name"`
	Online   bool   `json:"online"`
	// ProtocolVersion is the agent's wire protocol version (0 when the
	// agent predates the version field). The phone uses it to refuse
	// connecting to an incompatible agent.
	ProtocolVersion int `json:"protocolVersion,omitempty"`
}

// ErrorPayload: server -> client.
type ErrorPayload struct {
	Code    int    `json:"code"`
	Message string `json:"message"`
}
