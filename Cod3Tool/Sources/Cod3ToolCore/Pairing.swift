// Pairing.swift
// Pairing helpers: 6-digit code generation, relay tokens, and the QR payload
// that the agent displays for the phone to scan.
//
// The QR payload is a short, self-describing string so the phone can parse it
// without any prior state:
//
//     cod3tool://pair?code=123456&host=<signaling host>
//
// `code` is the 6-digit code shown on the tray; `host` is the signaling host
// (DECISIONS.md §17, emitted by the desktop agent). The phone always connects
// to the fixed public signaling endpoint (`Cod3ToolEndpoint.signalingBaseURL`),
// sends `pairingRequest{code}`, and the server matches it against the agent
// that registered that code.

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

    /// A parsed Cod3Tool pairing QR code.
    ///
    /// The QR encodes `cod3tool://pair?code=<6位碼>&host=<...>` (DECISIONS.md
    /// §17, emitted by the desktop agent in `MainForm.cs`). The phone only
    /// needs the `code` to pair — it always connects to the fixed public
    /// signaling endpoint (`Cod3ToolEndpoint.signalingBaseURL`). The `host`
    /// field is kept for informational / future host-key verification.
    public struct PairingInfo: Equatable, Sendable {
        /// The 6-digit pairing code.
        public let code: String
        /// The `host` (or legacy `relay`) query value, if present.
        public let host: String?
        /// Signaling server certificate fingerprint (fp=, DECISIONS
        /// section 19): the phone pins exactly this certificate.
        /// Nil for old QR codes.
        public let certFingerprint: String?

        public init(code: String, host: String? = nil, certFingerprint: String? = nil) {
            self.code = code
            self.host = host
            self.certFingerprint = certFingerprint
        }
    }

    /// Build the QR payload string for a given code and host.
    ///
    /// Format (DECISIONS.md §17, agent `MainForm.cs`):
    /// `cod3tool://pair?code=<6位碼>&host=<signaling host>`
    public static func qrPayload(code: String, host: String,
                                 fingerprint: String? = nil) -> String {
        var comps = URLComponents()
        comps.scheme = "cod3tool"
        comps.host = "pair"
        var items = [
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "host", value: host)
        ]
        if let fingerprint, !fingerprint.isEmpty {
            items.append(URLQueryItem(name: "fp", value: fingerprint))
        }
        comps.queryItems = items
        return comps.url!.absoluteString
    }

    /// Parse a QR payload back into a `PairingInfo`.
    ///
    /// Accepts the current `host=` field and the legacy `relay=` field.
    /// Returns `nil` for a wrong scheme/host or a missing/empty `code`.
    public static func parseQRPayload(_ string: String) -> PairingInfo? {
        guard let url = URL(string: string),
              url.scheme == "cod3tool",
              url.host == "pair",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        else { return nil }
        var code: String?
        var host: String?
        var fingerprint: String?
        for item in items {
            switch item.name {
            case "code": code = item.value
            case "host": host = item.value
            case "relay": if host == nil { host = item.value }  // legacy field
            case "fp": fingerprint = item.value
            default: break
            }
        }
        guard let code, !code.isEmpty else { return nil }
        return PairingInfo(code: code, host: host, certFingerprint: fingerprint)
    }

    /// Returns `true` if `code` is a valid 6-digit pairing code.
    public static func isValidCode(_ code: String) -> Bool {
        code.count == 6 && code.allSatisfy(\.isNumber)
    }

    /// Map a pairing result to the Chinese copy shown on the pairing screen.
    ///
    /// The signaling server sends English `reason` strings (see
    /// `Cod3ToolSignaling/cmd/server/main.go`); this maps them to the Chinese
    /// messages required by the pairing screen (DECISIONS.md §17).
    public static func chineseReason(for result: PairingResult) -> String {
        if result.ok { return "配對成功" }
        switch result.reason {
        case "rejected":
            return "電腦端已拒絕配對，請在電腦上重新允許"
        case "code not found or expired":
            return "配對碼不存在或已過期，請重新掃碼或輸入"
        case "too many attempts":
            return "嘗試次數過多，請在電腦端重新產生配對碼"
        case "pairing timed out":
            return "等待配對結果逾時，請重試"
        case "protocol incompatible":
            return "電腦端太舊，請更新電腦端"
        case .some(let reason):
            return "配對失敗：\(reason)"
        case nil:
            return "配對失敗，請重試"
        }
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
