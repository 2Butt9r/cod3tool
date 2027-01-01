// PairingServiceTests.swift
// Unit tests for PairingService 1/2 — ed25519 device key generation plus
// Keychain save/read/delete (todo: PairingService 1/2).
//
// Most tests use an in-memory KeychainStoring so they never touch the device
// Keychain; one test exercises the real KeychainStore with a unique test
// account (runs in the simulator under the app test host).

import XCTest
import Crypto
import Cod3ToolCore
@testable import Cod3ToolApp

/// In-memory KeychainStoring for deterministic unit tests.
private final class InMemoryKeychain: KeychainStoring {
    private var items: [String: Data] = [:]

    private func id(service: String, account: String) -> String {
        "\(service)|\(account)"
    }

    func save(data: Data, service: String, account: String) {
        items[id(service: service, account: account)] = data
    }

    func read(service: String, account: String) -> Data? {
        items[id(service: service, account: account)]
    }

    func delete(service: String, account: String) {
        items[id(service: service, account: account)] = nil
    }
}

final class PairingServiceTests: XCTestCase {
    private var keychain: InMemoryKeychain!
    private var service: PairingService!

    override func setUp() {
        super.setUp()
        keychain = InMemoryKeychain()
        service = PairingService(keychain: keychain)
    }

    override func tearDown() {
        keychain = nil
        service = nil
        super.tearDown()
    }

    func testGenerateAndStoreRoundTrip() throws {
        let stored = try service.generateAndStore()
        XCTAssertEqual(stored.publicKey.count, 32)
        XCTAssertEqual(stored.privateKey.count, 32)
        XCTAssertTrue(service.hasKey())

        let loaded = try service.load()
        XCTAssertEqual(loaded, stored)
    }

    func testGeneratedKeysAreUnique() throws {
        let first = try service.generateAndStore()
        let second = try service.generateAndStore()
        XCTAssertNotEqual(first.privateKey, second.privateKey)
        XCTAssertNotEqual(first.publicKey, second.publicKey)
        // Second generation replaces the first in the Keychain.
        XCTAssertEqual(try service.load(), second)
    }

    func testLoadWithoutStoredKeyThrows() {
        XCTAssertFalse(service.hasKey())
        XCTAssertThrowsError(try service.load()) {
            XCTAssertEqual($0 as? PairingService.Error, .noStoredKey)
        }
    }

    func testDeleteRemovesKey() throws {
        _ = try service.generateAndStore()
        XCTAssertTrue(service.hasKey())

        service.delete()
        XCTAssertFalse(service.hasKey())
        XCTAssertThrowsError(try service.load()) {
            XCTAssertEqual($0 as? PairingService.Error, .noStoredKey)
        }
    }

    func testDeleteWithoutStoredKeyDoesNotThrow() {
        XCTAssertNoThrow(service.delete())
    }

    func testLoadRejectsCorruptKeyMaterial() throws {
        _ = try service.generateAndStore()
        // Corrupt the private key so it no longer matches the public key.
        let stored = try service.load()
        var corrupted = stored.privateKey
        corrupted[0] ^= 0xFF
        let bad = PairingService.DeviceKey(publicKey: stored.publicKey,
                                           privateKey: corrupted)
        let data = try JSONEncoder().encode(bad)
        keychain.save(data: data, service: "com.butt9r.cod3tool.pairing", account: "deviceKey")

        XCTAssertThrowsError(try service.load()) {
            XCTAssertEqual($0 as? PairingService.Error, .invalidKey)
        }
    }

    func testStoredKeyCanSignAndVerify() throws {
        let stored = try service.generateAndStore()
        let loaded = try service.load()

        let privateKey = try Curve25519.Signing.PrivateKey(rawRepresentation: loaded.privateKey)
        let publicKey = try Curve25519.Signing.PublicKey(rawRepresentation: loaded.publicKey)
        let message = Data("cod3tool pairing".utf8)
        let signature = try privateKey.signature(for: message)

        XCTAssertTrue(publicKey.isValidSignature(signature, for: message))
        XCTAssertEqual(loaded.publicKey, stored.publicKey)
    }

    func testRealKeychainStoreRoundTrip() throws {
        // Exercises the real Keychain (simulator) with a unique test account
        // so the app's own device key item is never touched.
        let store = KeychainStore()
        let serviceId = "com.butt9r.cod3tool.tests.pairing"
        let account = "test.\(UUID().uuidString)"
        let payload = Data([0xDE, 0xAD, 0xBE, 0xEF])

        do {
            _ = try store.read(service: serviceId, account: account)
        } catch {
            // Unsigned simulator builds have no keychain entitlement
            // (errSecMissingEntitlement -34018); the real-Keychain path is
            // covered on device. Skip instead of failing CI.
            if String(describing: error).contains("-34018") {
                throw XCTSkip("keychain entitlement unavailable in unsigned simulator build")
            }
            throw error
        }
        XCTAssertNil(try store.read(service: serviceId, account: account))
        try store.save(data: payload, service: serviceId, account: account)
        XCTAssertEqual(try store.read(service: serviceId, account: account), payload)

        // Saving again updates in place rather than duplicating.
        let updated = Data([0x01, 0x02])
        try store.save(data: updated, service: serviceId, account: account)
        XCTAssertEqual(try store.read(service: serviceId, account: account), updated)

        try store.delete(service: serviceId, account: account)
        XCTAssertNil(try store.read(service: serviceId, account: account))
        // Deleting again is a no-op, not an error.
        XCTAssertNoThrow(try store.delete(service: serviceId, account: account))
    }

    // MARK: - Binding (todo: PairingService 2/2)

    private let hostA = Host(id: "computer-1", name: "My PC", os: "Windows")
    private let hostB = Host(id: "computer-2", name: "Office PC", os: "Windows")

    func testBindStoresTokenAndHostKey() throws {
        let hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITestKey cod3tool"
        try service.bind(host: hostA, token: "token-123", hostKey: hostKey)

        let binding = try service.binding(for: hostA.id)
        XCTAssertEqual(binding, PairingService.Binding(
            hostId: hostA.id, name: hostA.name,
            token: "token-123", hostKey: hostKey))
        XCTAssertEqual(try service.token(for: hostA.id), "token-123")
        XCTAssertEqual(try service.hostKey(for: hostA.id), hostKey)
    }

    func testBindWithoutHostKeyStoresNil() throws {
        _ = try service.bind(host: hostA, token: "token-abc")
        let binding = try service.binding(for: hostA.id)
        XCTAssertEqual(binding?.token, "token-abc")
        XCTAssertNil(binding?.hostKey)
        XCTAssertNil(try service.hostKey(for: hostA.id))
    }

    func testRebindReplacesTokenAndHostKey() throws {
        try service.bind(host: hostA, token: "old-token",
                         hostKey: "ssh-ed25519 OLD cod3tool")
        try service.bind(host: hostA, token: "new-token",
                         hostKey: "ssh-ed25519 NEW cod3tool")

        XCTAssertEqual(try service.token(for: hostA.id), "new-token")
        XCTAssertEqual(try service.hostKey(for: hostA.id),
                       "ssh-ed25519 NEW cod3tool")
    }

    func testBindingsAreIndependentPerHost() throws {
        try service.bind(host: hostA, token: "token-a", hostKey: "key-a")
        try service.bind(host: hostB, token: "token-b", hostKey: "key-b")

        XCTAssertEqual(try service.token(for: hostA.id), "token-a")
        XCTAssertEqual(try service.token(for: hostB.id), "token-b")
        XCTAssertEqual(try service.hostKey(for: hostA.id), "key-a")
        XCTAssertEqual(try service.hostKey(for: hostB.id), "key-b")
    }

    func testBindingForUnboundHostReturnsNil() throws {
        XCTAssertNil(try service.binding(for: hostA.id))
        XCTAssertNil(try service.token(for: hostA.id))
        XCTAssertNil(try service.hostKey(for: hostA.id))
    }

    func testUnbindRemovesBinding() throws {
        try service.bind(host: hostA, token: "token-123", hostKey: "key-a")
        try service.unbind(hostId: hostA.id)

        XCTAssertNil(try service.binding(for: hostA.id))
        XCTAssertNil(try service.token(for: hostA.id))
        XCTAssertNil(try service.hostKey(for: hostA.id))
    }

    func testUnbindKeepsOtherHostsAndDeviceKey() throws {
        _ = try service.generateAndStore()
        try service.bind(host: hostA, token: "token-a")
        try service.bind(host: hostB, token: "token-b")

        try service.unbind(hostId: hostA.id)

        XCTAssertNil(try service.binding(for: hostA.id))
        XCTAssertEqual(try service.token(for: hostB.id), "token-b")
        // Unbinding a computer must not touch the device key.
        XCTAssertTrue(service.hasKey())
    }

    func testUnbindWithoutBindingDoesNotThrow() {
        XCTAssertNoThrow(try service.unbind(hostId: hostA.id))
    }

    // MARK: - Chinese error mapping (todo: PairingService 2/2)

    func testChineseErrorForKnownReasons() {
        XCTAssertEqual(
            PairingService.chineseError(reason: "code not found or expired"),
            "配對碼不存在或已過期，請重新掃碼或輸入")
        XCTAssertEqual(
            PairingService.chineseError(reason: "too many attempts"),
            "嘗試次數過多，請在電腦端重新產生配對碼")
        XCTAssertEqual(
            PairingService.chineseError(reason: "pairing timed out"),
            "等待配對結果逾時，請重試")
        XCTAssertEqual(
            PairingService.chineseError(reason: "rejected"),
            "電腦端已拒絕配對，請在電腦上重新允許")
    }

    func testChineseErrorForUnknownOrMissingReason() {
        XCTAssertEqual(
            PairingService.chineseError(reason: "something new"),
            "配對失敗：something new")
        XCTAssertEqual(
            PairingService.chineseError(reason: nil),
            "配對失敗，請重試")
    }
}
