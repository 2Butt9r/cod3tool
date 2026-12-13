// Pairing.swift
// Pairing helpers: 6-digit code generation, relay tokens, and the QR payload
// that the agent displays for the phone to scan.
//
// The QR payload is a short, self-describing string so the phone can parse it
// without any prior state:
//
//     cod3tool://pair?code=123456&relay=wss://host:18443
//
// `code` is the 6-digit code shown on the tray; `relay` is the signaling
// server's WSS base URL (the same host the phone uses for signaling). The
// phone opens a signaling connection, sends `pairingRequest{code}`, and the
// server matches it against the agent that registered that code.

import Foundation

public enum Pairing {
    /// Generate a 6-digit numeric pairing code.
    ///
    /// Uses `SystemRandomNumberGenerator` (CSPRNG) so the code is not
    /// guessable. Six digits = 1,000,000 possibilities; combined with a short
    /// TTL and per-code attempt limiting this is acceptable for a local
    /// pairing UX (the phone must be physically present to scan the QR).
    public static func makeCode() -> String {
        let n = Int.random(in: 0..<1_000_000, using: &systemRNG)
        return String(format: "%06d", n)
    }

    /// Generate an opaque relay token (32 random bytes, base64url).
    ///
    /// Uses the platform CSPRNG via `Int.random` (which on Apple uses
    /// `arc4random`-backed `SystemRandomNumberGenerator` and on Linux uses
    /// `/dev/urandom`), so this is portable to Linux CI.
    public static func makeToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        for i in bytes.indices {
            bytes[i] = UInt8.random(in: 0...255)
        }
        return Data(bytes).base64URLEncodedString()
    }

    /// Build the QR payload string for a given code and relay base URL.
    public static func qrPayload(code: String, relayBaseURL: URL) -> String {
        var comps = URLComponents()
        comps.scheme = "cod3tool"
        comps.host = "pair"
        comps.queryItems = [
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "relay", value: relayBaseURL.absoluteString)
        ]
        return comps.url!.absoluteString
    }

    /// Parse a QR payload back into (code, relayBaseURL).
    public static func parseQRPayload(_ string: String) -> (code: String, relayBaseURL: URL)? {
        guard let url = URL(string: string),
              url.scheme == "cod3tool",
              url.host == "pair",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        else { return nil }
        var code: String?
        var relay: URL?
        for item in items {
            switch item.name {
            case "code": code = item.value
            case "relay": relay = item.value.flatMap(URL.init(string:))
            default: break
            }
        }
        guard let code, let relay else { return nil }
        return (code, relay)
    }
}

// MARK: - base64url

extension Data {
    /// RFC 4648 base64url (no padding) — safe for tokens in URLs.
    public func base64URLEncodedString() -> String {
        return base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

// Shared CSPRNG so `Int.random(in:using:)` is deterministic to replace.
private var systemRNG = SystemRandomNumberGenerator()
