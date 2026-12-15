// PairingTokenStoreTests.swift
// Unit tests for PairingTokenStore — the "approved 存 token" step of the
// pairing screen (todo: iPhone 配對流程 2/3).
//
// Each test uses its own UserDefaults suite so tests never touch the app's
// real standard defaults.

import XCTest
import Cod3ToolCore
@testable import Cod3ToolApp

final class PairingTokenStoreTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var store: PairingTokenStore!

    override func setUp() {
        super.setUp()
        suiteName = "cod3tool.tests.pairing.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removeObject(forKey: "cod3tool.pairing.current")
        store = PairingTokenStore(defaults: defaults)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        store = nil
        super.tearDown()
    }

    private func makeResult(ok: Bool, token: String? = "tok-123",
                            computerId: String? = "pc-001") -> PairingResult {
        PairingResult(ok: ok, pairingToken: token, computerDeviceId: computerId,
                      reason: ok ? nil : "code not found or expired")
    }

    func testSaveSuccessPersistsEntry() {
        store.save(makeResult(ok: true), phoneId: "phone-1")

        let entry = store.load()
        XCTAssertNotNil(entry)
        XCTAssertEqual(entry?.token, "tok-123")
        XCTAssertEqual(entry?.computerDeviceId, "pc-001")
        XCTAssertEqual(entry?.phoneId, "phone-1")
        XCTAssertNotNil(entry?.pairedAt)
    }

    func testSaveFailedResultPersistsNothing() {
        store.save(makeResult(ok: false, token: nil), phoneId: "phone-1")
        XCTAssertNil(store.load())
    }

    func testSaveSuccessWithoutTokenPersistsNothing() {
        store.save(makeResult(ok: true, token: nil), phoneId: "phone-1")
        XCTAssertNil(store.load())
    }

    func testLoadEmptyStoreReturnsNil() {
        XCTAssertNil(store.load())
    }

    func testClearRemovesEntry() {
        store.save(makeResult(ok: true), phoneId: "phone-1")
        XCTAssertNotNil(store.load())

        store.clear()
        XCTAssertNil(store.load())
    }

    func testNewSaveReplacesOldEntry() {
        store.save(makeResult(ok: true, token: "tok-old", computerId: "pc-old"),
                   phoneId: "phone-1")
        store.save(makeResult(ok: true, token: "tok-new", computerId: "pc-new"),
                   phoneId: "phone-1")

        let entry = store.load()
        XCTAssertEqual(entry?.token, "tok-new")
        XCTAssertEqual(entry?.computerDeviceId, "pc-new")
    }
}
