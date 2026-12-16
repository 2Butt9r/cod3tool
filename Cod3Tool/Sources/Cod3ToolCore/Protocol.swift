// Protocol.swift
// The Cod3Tool signaling + relay wire protocol.
//
// Transport: WebSocket (WSS) over HTTPS. Every message is a single JSON
// document of shape:
//
//     { "type": <MessageKind>, "deviceId": <string>, "payload": <object> }
//
// The relay itself does NOT parse payloads: after pairing, the phone and the
// agent open a *second* WebSocket each with `?relay=<pairingToken>` and the
// server bridges raw binary frames between them. The SSH/SFTP/PTY traffic
// inside that channel is end-to-end encrypted, so the relay never sees
// plaintext.

import Foundation

/// Discriminator for every wire message.
public enum MessageKind: String, Codable, CaseIterable, Sendable {
    // Pairing
    case pairingRequest   // phone -> server: I scanned a code, pair me
    case pairingResponse  // server -> phone: pairing result + token
    case pairingCode      // agent -> server: register a pending pairing code
    case pairingStatus    // server -> agent: a phone requested my code
    case pairingDecision  // agent -> server: user approved / rejected

    // Lifecycle / status
    case register         // agent -> server: announce this computer is online
    case registerAck      // server -> agent: registered
    case status           // server -> phone: computer online/offline
    case computers        // server -> phone: roster of paired computers
    case heartbeat        // agent -> server: keepalive
    case heartbeatAck     // server -> agent
    case disconnect       // either -> server: intentional close

    // Phone lifecycle / unbind
    case phoneHello       // phone -> server: first msg, establish phone id
    case unbind           // phone -> server: remove a pairing
    case unbindAck        // server -> phone: unbind result
    case unbindNotification // server -> agent: a phone unbound

    // Relay
    case relayReady       // server -> both: your peer connected, channel open
    case relayClosed      // server -> either: peer left / channel closed

    // Errors
    case error
}

/// A single wire message.
public struct WireMessage: Codable, Sendable, Equatable {
    public let type: MessageKind
    public let deviceId: String
    public let payload: Payload

    public init(type: MessageKind, deviceId: String, payload: Payload = .none) {
        self.type = type
        self.deviceId = deviceId
        self.payload = payload
    }

    /// The payload is a tagged union so each message type carries exactly the
    /// fields it needs. Decoding is lenient: unknown fields are ignored.
    public enum Payload: Codable, Sendable, Equatable {
        case none
        case pairingRequest(PairingRequest)
        case pairingResponse(PairingResponse)
        case pairingCode(PairingCode)
        case pairingStatus(PairingStatus)
        case pairingDecision(PairingDecision)
        case register(Register)
        case registerAck(RegisterAck)
        case status(Status)
        case computers(ComputersPayload)
        case error(ErrorPayload)
        case phoneHello(PhoneHello)
        case unbind(Unbind)
        case unbindAck(UnbindAck)
        case unbindNotification(UnbindNotification)

        // MARK: - Coding

        private enum CodingKeys: String, CodingKey {
            case pairingRequest, pairingResponse, pairingCode, pairingStatus
            case pairingDecision
            case register, registerAck, status, computers, error
            case phoneHello, unbind, unbindAck, unbindNotification
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            if let v = try c.decodeIfPresent(PairingRequest.self, forKey: .pairingRequest) {
                self = .pairingRequest(v)
            } else if let v = try c.decodeIfPresent(PairingResponse.self, forKey: .pairingResponse) {
                self = .pairingResponse(v)
            } else if let v = try c.decodeIfPresent(PairingCode.self, forKey: .pairingCode) {
                self = .pairingCode(v)
            } else if let v = try c.decodeIfPresent(PairingStatus.self, forKey: .pairingStatus) {
                self = .pairingStatus(v)
            } else if let v = try c.decodeIfPresent(PairingDecision.self, forKey: .pairingDecision) {
                self = .pairingDecision(v)
            } else if let v = try c.decodeIfPresent(Register.self, forKey: .register) {
                self = .register(v)
            } else if let v = try c.decodeIfPresent(RegisterAck.self, forKey: .registerAck) {
                self = .registerAck(v)
            } else if let v = try c.decodeIfPresent(Status.self, forKey: .status) {
                self = .status(v)
            } else if let v = try c.decodeIfPresent(ComputersPayload.self, forKey: .computers) {
                self = .computers(v)
            } else if let v = try c.decodeIfPresent(ErrorPayload.self, forKey: .error) {
                self = .error(v)
            } else if let v = try c.decodeIfPresent(PhoneHello.self, forKey: .phoneHello) {
                self = .phoneHello(v)
            } else if let v = try c.decodeIfPresent(Unbind.self, forKey: .unbind) {
                self = .unbind(v)
            } else if let v = try c.decodeIfPresent(UnbindAck.self, forKey: .unbindAck) {
                self = .unbindAck(v)
            } else if let v = try c.decodeIfPresent(UnbindNotification.self, forKey: .unbindNotification) {
                self = .unbindNotification(v)
            } else {
                self = .none
            }
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .none:
                break
            case .pairingRequest(let v): try c.encode(v, forKey: .pairingRequest)
            case .pairingResponse(let v): try c.encode(v, forKey: .pairingResponse)
            case .pairingCode(let v): try c.encode(v, forKey: .pairingCode)
            case .pairingStatus(let v): try c.encode(v, forKey: .pairingStatus)
            case .pairingDecision(let v): try c.encode(v, forKey: .pairingDecision)
            case .register(let v): try c.encode(v, forKey: .register)
            case .registerAck(let v): try c.encode(v, forKey: .registerAck)
            case .status(let v): try c.encode(v, forKey: .status)
            case .computers(let v): try c.encode(v, forKey: .computers)
            case .error(let v): try c.encode(v, forKey: .error)
            case .phoneHello(let v): try c.encode(v, forKey: .phoneHello)
            case .unbind(let v): try c.encode(v, forKey: .unbind)
            case .unbindAck(let v): try c.encode(v, forKey: .unbindAck)
            case .unbindNotification(let v): try c.encode(v, forKey: .unbindNotification)
            }
        }
    }

    /// Decode a raw JSON document into a `WireMessage`.
    public static func decode(_ data: Data) throws -> WireMessage {
        try JSONDecoder().decode(WireMessage.self, from: data)
    }

    /// Encode to a JSON document ready to send over the wire.
    public func encode() throws -> Data {
        try JSONEncoder().encode(self)
    }
}

// MARK: - Payload bodies

/// phone -> server: "I scanned code X, pair me with that computer."
public struct PairingRequest: Codable, Sendable, Equatable {
    public let phoneId: String
    public let code: String
    /// This phone's protocol version (DECISIONS.md §18). Optional so a peer
    /// that never sends one still decodes (missing = too old).
    public let protocolVersion: Int?
    public init(phoneId: String, code: String, protocolVersion: Int? = nil) {
        self.phoneId = phoneId
        self.code = code
        self.protocolVersion = protocolVersion
    }
}

/// server -> phone: result of the pairing attempt.
public struct PairingResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    /// Present on success: the token to open the relay channel.
    public let pairingToken: String?
    /// The computer's persistent device id (for the phone's host list).
    public let computerDeviceId: String?
    /// Present on failure: human-readable reason.
    public let reason: String?
    /// The computer's protocol version (DECISIONS.md §18); nil when the
    /// computer is too old to report one.
    public let agentProtocolVersion: Int?
    public init(ok: Bool, pairingToken: String? = nil, computerDeviceId: String? = nil,
                reason: String? = nil, agentProtocolVersion: Int? = nil) {
        self.ok = ok
        self.pairingToken = pairingToken
        self.computerDeviceId = computerDeviceId
        self.reason = reason
        self.agentProtocolVersion = agentProtocolVersion
    }
}

/// agent -> server: "I'm offering this 6-digit code for pairing."
public struct PairingCode: Codable, Sendable, Equatable {
    public let code: String
    /// How long the code is valid (seconds).
    public let ttlSeconds: Int
    public init(code: String, ttlSeconds: Int) {
        self.code = code
        self.ttlSeconds = ttlSeconds
    }
}

/// server -> agent: "a phone is trying to pair with your code."
public struct PairingStatus: Codable, Sendable, Equatable {
    public let code: String
    public let phoneId: String
    public let action: Action
    /// Present on approved: the relay token issued for this pairing.
    public let pairingToken: String?
    /// The phone's protocol version (DECISIONS.md §18); nil when the phone
    /// is too old to report one.
    public let phoneProtocolVersion: Int?
    public enum Action: String, Codable, Sendable {
        case requested  // a phone asked to pair
        case approved   // pairing succeeded, relay token issued
        case rejected   // pairing failed / expired
    }
    public init(code: String, phoneId: String, action: Action, pairingToken: String? = nil,
                phoneProtocolVersion: Int? = nil) {
        self.code = code
        self.phoneId = phoneId
        self.action = action
        self.pairingToken = pairingToken
        self.phoneProtocolVersion = phoneProtocolVersion
    }
}

/// agent -> server: the user's allow/reject choice for a pending pairing.
public struct PairingDecision: Codable, Sendable, Equatable {
    public let code: String
    public let phoneId: String
    public let action: Action
    /// Present on reject: human-readable reason forwarded to the phone
    /// (e.g. the Chinese "手機端太舊，請更新 App", DECISIONS.md §18).
    public let reason: String?
    public enum Action: String, Codable, Sendable {
        case approved
        case rejected
    }
    public init(code: String, phoneId: String, action: Action, reason: String? = nil) {
        self.code = code
        self.phoneId = phoneId
        self.action = action
        self.reason = reason
    }
}

/// agent -> server: announce this computer.
public struct Register: Codable, Sendable, Equatable {
    public let name: String
    public let os: String
    public let version: String
    /// The agent's SSH host public key (OpenSSH format, e.g.
    /// "ssh-ed25519 AAAA... agent"). Public key only — never a private key.
    public let hostKey: String?
    /// The agent's protocol version (DECISIONS.md §18); nil when the agent
    /// is too old to report one.
    public let protocolVersion: Int?
    public init(name: String, os: String, version: String, hostKey: String? = nil,
                protocolVersion: Int? = nil) {
        self.name = name
        self.os = os
        self.version = version
        self.hostKey = hostKey
        self.protocolVersion = protocolVersion
    }
}

/// server -> agent: registration accepted.
public struct RegisterAck: Codable, Sendable, Equatable {
    public let deviceId: String
    public init(deviceId: String) { self.deviceId = deviceId }
}

/// server -> phone: a computer's online state changed.
public struct Status: Codable, Sendable, Equatable {
    public let computerDeviceId: String
    public let online: Bool
    public let name: String?
    public init(computerDeviceId: String, online: Bool, name: String? = nil) {
        self.computerDeviceId = computerDeviceId
        self.online = online
        self.name = name
    }
}

/// server -> phone: the roster of computers the phone can see.
public struct ComputersPayload: Codable, Sendable, Equatable {
    public let computers: [ComputerInfo]
    public init(computers: [ComputerInfo]) {
        self.computers = computers
    }
}

/// One entry in the computer roster.
public struct ComputerInfo: Codable, Sendable, Equatable {
    public let deviceId: String
    public let name: String
    public let online: Bool
    /// The computer's protocol version (DECISIONS.md §18); nil when the
    /// computer is too old to report one.
    public let protocolVersion: Int?
    public init(deviceId: String, name: String, online: Bool, protocolVersion: Int? = nil) {
        self.deviceId = deviceId
        self.name = name
        self.online = online
        self.protocolVersion = protocolVersion
    }
}

/// Error payload.
public struct ErrorPayload: Codable, Sendable, Equatable {
    public let code: Int
    public let message: String
    public init(code: Int, message: String) {
        self.code = code
        self.message = message
    }
}

/// phone -> server: first message on the phone's signaling socket;
/// establishes the phone id so the server can answer with the per-phone roster.
public struct PhoneHello: Codable, Sendable, Equatable {
    public let phoneId: String
    public init(phoneId: String) { self.phoneId = phoneId }
}

/// phone -> server: remove the pairing between this phone and the given computer.
public struct Unbind: Codable, Sendable, Equatable {
    public let phoneId: String
    public let computerDeviceId: String
    public init(phoneId: String, computerDeviceId: String) {
        self.phoneId = phoneId
        self.computerDeviceId = computerDeviceId
    }
}

/// server -> phone: result of an unbind attempt.
public struct UnbindAck: Codable, Sendable, Equatable {
    public let ok: Bool
    public let computerDeviceId: String?
    public let reason: String?
    public init(ok: Bool, computerDeviceId: String? = nil, reason: String? = nil) {
        self.ok = ok
        self.computerDeviceId = computerDeviceId
        self.reason = reason
    }
}

/// server -> agent: a phone removed its pairing with this computer.
public struct UnbindNotification: Codable, Sendable, Equatable {
    public let phoneId: String
    public let computerDeviceId: String
    public init(phoneId: String, computerDeviceId: String) {
        self.phoneId = phoneId
        self.computerDeviceId = computerDeviceId
    }
}

