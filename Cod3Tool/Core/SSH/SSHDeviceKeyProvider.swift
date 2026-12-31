// SSHDeviceKeyProvider.swift
// The phone's ed25519 keypair for SSH publickey auth against the agent's
// local SSH server (user "cod3", see SshServerService.cs).
//
// The key is generated once with CryptoKit and persisted in UserDefaults as
// the raw 32-byte secret. (Interim storage — the Keychain wrapper is a
// separate todo item; the key is device-local and only ever sent as a
// signature over the SSH handshake, never as a secret over the wire.)
//
// `privateKeyPEM()` emits the OpenSSH format that
// `SSHChannelProviderAdapter.parseEd25519Key` accepts:
//   checkint(4) checkint(4) "openssh-key-v1\0"
//   string "ssh-ed25519" string pubkey(32) string secret(64)
//   string comment checkint(4) checkint(4) padding

import Foundation
import CryptoKit

public protocol SSHDeviceKeyProviding: Sendable {
    /// The username the agent's SSH server accepts.
    var username: String { get }
    /// The device's ed25519 private key in OpenSSH PEM format.
    func privateKeyPEM() throws -> String
}

public enum SSHDeviceKeyError: LocalizedError {
    case badStoredKey
    public var errorDescription: String? {
        switch self {
        case .badStoredKey: return "本機的 SSH 金鑰損毀，請重裝 App"
        }
    }
}

public struct LocalDeviceKeyProvider: SSHDeviceKeyProviding {
    /// The agent's SSH server only accepts this user (SshServerService.cs).
    public let username = "cod3"

    private let defaults: UserDefaults
    private let keyID: String

    public init(defaults: UserDefaults = .standard, keyID: String = "cod3tool.device.key") {
        self.defaults = defaults
        self.keyID = keyID
    }

    /// Load (or generate) the raw 32-byte ed25519 secret.
    public func rawPrivateKey() throws -> Data {
        if let stored = defaults.data(forKey: keyID), stored.count == 32 {
            return stored
        }
        let key = Curve25519.Signing.PrivateKey()
        let data = Data(key.rawRepresentation)
        defaults.set(data, forKey: keyID)
        return data
    }

    public func privateKeyPEM() throws -> String {
        try Self.opensshPEM(rawPrivateKey: try rawPrivateKey())
    }

    /// Build an OpenSSH-format ed25519 private key PEM from the raw 32-byte
    /// secret.
    public static func opensshPEM(rawPrivateKey: Data) throws -> String {
        guard rawPrivateKey.count == 32 else {
            throw SSHDeviceKeyError.badStoredKey
        }
        let private32 = rawPrivateKey
        let public32 = Data(
            try Curve25519.Signing.PrivateKey(rawRepresentation: private32)
                .publicKey.rawRepresentation
        )
        let checkint = Data([UInt8](repeating: 0xA5, count: 4))
        // Private section: checkint x2, keytype, pubkey, secret||pubkey,
        // comment, padding to a multiple of 8.
        var priv = Data()
        priv.append(checkint)
        priv.append(checkint)
        priv.appendSSHString("ssh-ed25519")
        priv.appendSSHString(public32)
        priv.appendSSHString(private32 + public32)
        priv.appendSSHString("cod3tool@iphone")
        var pad = 1
        while priv.count % 8 != 0 {
            priv.append(UInt8(pad & 0xFF))
            pad += 1
        }
        // Outer openssh-key-v1: magic, ciphername, kdfname, kdfoptions,
        // nkeys, public key blob, private section.
        var pubBlob = Data()
        pubBlob.appendSSHString("ssh-ed25519")
        pubBlob.appendSSHString(public32)
        var body = Data()
        body.append(contentsOf: [0x6f, 0x70, 0x65, 0x6e, 0x73, 0x73, 0x68, 0x2d,
                                 0x6b, 0x65, 0x79, 0x2d, 0x76, 0x31, 0x00])
        body.appendSSHString("none")
        body.appendSSHString("none")
        body.appendSSHString(Data())
        body.append(contentsOf: [0, 0, 0, 1])
        body.appendSSHString(pubBlob)
        body.appendSSHString(priv)
        let b64 = body.base64EncodedString()
        var lines = ["-----BEGIN OPENSSH PRIVATE KEY-----"]
        var index = b64.startIndex
        while index < b64.endIndex {
            let end = b64.index(index, offsetBy: 70, limitedBy: b64.endIndex) ?? b64.endIndex
            lines.append(String(b64[index..<end]))
            index = end
        }
        lines.append("-----END OPENSSH PRIVATE KEY-----")
        return lines.joined(separator: "\n")
    }
}

private extension Data {
    mutating func appendSSHString(_ value: String) {
        appendUInt32BE(UInt32(value.utf8.count))
        append(contentsOf: value.utf8)
    }

    mutating func appendSSHString(_ value: Data) {
        appendUInt32BE(UInt32(value.count))
        append(value)
    }

    mutating func appendUInt32BE(_ value: UInt32) {
        append(UInt8((value >> 24) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8(value & 0xFF))
    }
}
