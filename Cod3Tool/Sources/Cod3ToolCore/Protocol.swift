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

    // Lifecycle / status
    case register         // agent -> server: announce this computer is online
    case registerAck      // server -> agent: registered
    case status           // server -> phone: computer online/offline
    case heartbeat        // agent -> server: keepalive
    case heartbeatAck     // server -> agent
    case disconnect       // either -> server: intentional close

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
        case register(Register)
        case registerAck(RegisterAck)
        case status(Status)
        case error(ErrorPayload)

        // MARK: - Coding

        private enum CodingKeys: String, CodingKey {
            case pairingRequest, pairingResponse, pairingCode, pairingStatus
            case register, registerAck, status, error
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
            } else if let v = try c.decodeIfPresent(Register.self, forKey: .register) {
                self = .register(v)
            } else if let v = try c.decodeIfPresent(RegisterAck.self, forKey: .registerAck) {
                self = .registerAck(v)
            } else if let v = try c.decodeIfPresent(Status.self, forKey: .status) {
                self = .status(v)
            } else if let v = try c.decodeIfPresent(ErrorPayload.self, forKey: .error) {
                self = .error(v)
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
            case .register(let v): try c.encode(v, forKey: .register)
            case .registerAck(let v): try c.encode(v, forKey: .registerAck)
            case .status(let v): try c.encode(v, forKey: .status)
            case .error(let v): try c.encode(v, forKey: .error)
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
    public init(phoneId: String, code: String) {
        self.phoneId = phoneId
        self.code = code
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
    public init(ok: Bool, pairingToken: String? = nil, computerDeviceId: String? = nil, reason: String? = nil) {
        self.ok = ok
        self.pairingToken = pairingToken
        self.computerDeviceId = computerDeviceId
        self.reason = reason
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
    public enum Action: String, Codable, Sendable {
        case requested  // a phone asked to pair
        case approved   // pairing succeeded, relay token issued
        case rejected   // pairing failed / expired
    }
    public init(code: String, phoneId: String, action: Action) {
        self.code = code
        self.phoneId = phoneId
        self.action = action
    }
}

/// agent -> server: announce this computer.
public struct Register: Codable, Sendable, Equatable {
    public let name: String
    public let os: String
    public let version: String
    public init(name: String, os: String, version: String) {
        self.name = name
        self.os = os
        self.version = version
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

/// Error payload.
public struct ErrorPayload: Codable, Sendable, Equatable {
    public let code: Int
    public let message: String
    public init(code: Int, message: String) {
        self.code = code
        self.message = message
    }
}

