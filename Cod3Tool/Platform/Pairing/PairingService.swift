// PairingService.swift
// ed25519 device key + per-computer bindings (todo: PairingService 1/2 + 2/2).
//
// Part 1/2: the phone keeps a single ed25519 keypair. The private key lives
// only in the Keychain (ThisDeviceOnly, so it is never backed up or synced to
// another device). The 32-byte raw public key is what the phone will send
// during pairing so the computer can bind the phone identity.
//
// Part 2/2: binding = storing the relay pairing token plus the computer's
// SSH host public key (OpenSSH format) per computer deviceId; unbind removes
// it; `chineseError(reason:)` maps the signaling server's pairing failure
// reasons (code expired / wrong / ...) to the Chinese copy shown in the UI.
//
// Keychain access goes through the `KeychainStoring` protocol so unit tests
// can substitute an in-memory implementation.

import Foundation
import Crypto
import Security
import Cod3ToolCore

/// Abstraction over the small Keychain surface PairingService needs.
protocol KeychainStoring {
    func save(data: Data, service: String, account: String) throws
    /// Returns nil when no item exists for (service, account).
    func read(service: String, account: String) throws -> Data?
    /// Deleting a non-existent item is not an error.
    func delete(service: String, account: String) throws
}

/// Real Keychain implementation (generic password items).
struct KeychainStore: KeychainStoring {
    func save(data: Data, service: String, account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        switch updateStatus {
        case errSecSuccess:
            return
        case errSecItemNotFound:
            var addQuery = query
            for (key, value) in attributes { addQuery[key] = value }
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw PairingService.Error.keychain(status: addStatus)
            }
        default:
            throw PairingService.Error.keychain(status: updateStatus)
        }
    }

    func read(service: String, account: String) throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else {
                throw PairingService.Error.keychain(status: status)
            }
            return data
        case errSecItemNotFound:
            return nil
        default:
            throw PairingService.Error.keychain(status: status)
        }
    }

    func delete(service: String, account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw PairingService.Error.keychain(status: status)
        }
    }
}

/// Owns the phone's ed25519 device key: generation, Keychain storage, and
/// validation. Part 1/2 of the PairingService todo; binding/unbind logic
/// lands in part 2/2.
final class PairingService {
    /// Raw ed25519 key material: 32-byte public key + 32-byte private key.
    struct DeviceKey: Codable, Equatable {
        let publicKey: Data
        let privateKey: Data
    }

    enum Error: LocalizedError, Equatable {
        case keychain(status: OSStatus)
        case noStoredKey
        case invalidKey

        var errorDescription: String? {
            switch self {
            case .keychain(let status):
                return "Keychain 存取失敗（\(status)）"
            case .noStoredKey:
                return "找不到裝置金鑰"
            case .invalidKey:
                return "裝置金鑰損毀，請重新配對"
            }
        }
    }

    private static let service = "com.butt9r.cod3tool.pairing"
    private static let account = "deviceKey"

    private let keychain: KeychainStoring

    init(keychain: KeychainStoring = KeychainStore()) {
        self.keychain = keychain
    }

    /// True when a device key is already stored in the Keychain.
    func hasKey() -> Bool {
        (try? keychain.read(service: Self.service, account: Self.account)) != nil
    }

    /// Generate a fresh ed25519 keypair and store it in the Keychain,
    /// replacing any previously stored key.
    @discardableResult
    func generateAndStore() throws -> DeviceKey {
        let privateKey = Curve25519.Signing.PrivateKey()
        let key = DeviceKey(
            publicKey: privateKey.publicKey.rawRepresentation,
            privateKey: privateKey.rawRepresentation
        )
        let data = try JSONEncoder().encode(key)
        try keychain.save(data: data, service: Self.service, account: Self.account)
        return key
    }

    /// Load the stored device key, validating that the private key still
    /// corresponds to the stored public key.
    func load() throws -> DeviceKey {
        guard let data = try keychain.read(service: Self.service, account: Self.account) else {
            throw Error.noStoredKey
        }
        let key = try JSONDecoder().decode(DeviceKey.self, from: data)
        let privateKey = try Curve25519.Signing.PrivateKey(rawRepresentation: key.privateKey)
        guard privateKey.publicKey.rawRepresentation == key.publicKey else {
            throw Error.invalidKey
        }
        return key
    }

    /// Remove the stored device key from the Keychain.
    func delete() {
        try? keychain.delete(service: Self.service, account: Self.account)
    }
}

// MARK: - Binding (todo: PairingService 2/2)

extension PairingService {
    /// One persisted binding: the relay pairing token plus the computer's
    /// SSH host public key (OpenSSH format, e.g. "ssh-ed25519 AAAA... name"),
    /// keyed by the computer's persistent deviceId.
    struct Binding: Codable, Equatable {
        let hostId: String
        let name: String
        let token: String
        /// The computer's SSH host public key, if the agent advertised one.
        let hostKey: String?
    }

    private static func bindingAccount(hostId: String) -> String {
        "binding.\(hostId)"
    }

    /// Persist a binding for a computer (pairing success). Re-pairing the
    /// same computer replaces the previous token / host key.
    @discardableResult
    func bind(host: Host, token: String, hostKey: String? = nil) throws -> Binding {
        let binding = Binding(hostId: host.id, name: host.name,
                              token: token, hostKey: hostKey)
        let data = try JSONEncoder().encode(binding)
        try keychain.save(data: data, service: Self.service,
                          account: Self.bindingAccount(hostId: host.id))
        return binding
    }

    /// The stored binding for a computer, or nil when not bound.
    func binding(for hostId: String) throws -> Binding? {
        guard let data = try keychain.read(service: Self.service,
                                           account: Self.bindingAccount(hostId: hostId))
        else { return nil }
        return try JSONDecoder().decode(Binding.self, from: data)
    }

    /// The relay token for a bound computer, if any.
    func token(for hostId: String) throws -> String? {
        try binding(for: hostId)?.token
    }

    /// The computer's SSH host public key, if one was stored at bind time.
    func hostKey(for hostId: String) throws -> String? {
        try binding(for: hostId)?.hostKey
    }

    /// Remove a binding (unbind). Deleting a non-existent binding is not an
    /// error.
    func unbind(hostId: String) throws {
        try keychain.delete(service: Self.service,
                            account: Self.bindingAccount(hostId: hostId))
    }

    /// Chinese copy for a pairing failure `reason` from the signaling server
    /// (see `Cod3ToolSignaling/cmd/server/main.go`): code expired / wrong,
    /// too many attempts, timeout, rejected, or an unknown reason.
    static func chineseError(reason: String?) -> String {
        switch reason {
        case "rejected":
            return "電腦端已拒絕配對，請在電腦上重新允許"
        case "code not found or expired":
            return "配對碼不存在或已過期，請重新掃碼或輸入"
        case "too many attempts":
            return "嘗試次數過多，請在電腦端重新產生配對碼"
        case "pairing timed out":
            return "等待配對結果逾時，請重試"
        case .some(let reason):
            return "配對失敗：\(reason)"
        case nil:
            return "配對失敗，請重試"
        }
    }
}

