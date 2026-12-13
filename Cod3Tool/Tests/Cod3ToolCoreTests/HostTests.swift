// HostTests.swift
// Tests for the in-memory host store and Host value semantics.

import XCTest
@testable import Cod3ToolCore

final class HostTests: XCTestCase {
    func testUpsertAndLoad() async throws {
        let store = MemoryHostStore()
        try await store.upsert(Host(id: "c1", name: "Mac", os: "macos", online: true))
        try await store.upsert(Host(id: "c2", name: "PC", os: "windows"))
        let hosts = try await store.load()
        XCTAssertEqual(hosts.count, 2)
        // Sorted by name.
        XCTAssertEqual(hosts.first?.id, "c1")
    }

    func testUpsertReplacesSameId() async throws {
        let store = MemoryHostStore()
        try await store.upsert(Host(id: "c1", name: "Old", online: false))
        try await store.upsert(Host(id: "c1", name: "New", online: true))
        let hosts = try await store.load()
        XCTAssertEqual(hosts.count, 1)
        XCTAssertEqual(hosts.first?.name, "New")
        XCTAssertEqual(hosts.first?.online, true)
    }

    func testRemove() async throws {
        let store = MemoryHostStore(existing: [
            Host(id: "c1", name: "A"), Host(id: "c2", name: "B")
        ])
        try await store.remove(id: "c1")
        let hosts = try await store.load()
        XCTAssertEqual(hosts.count, 1)
        XCTAssertEqual(hosts.first?.id, "c2")
    }

    func testHostCodableRoundTrip() throws {
        let h = Host(id: "c1", name: "Mac", os: "macos", version: "14",
                     lastSeen: Date(timeIntervalSince1970: 1000), online: true)
        let data = try JSONEncoder().encode(h)
        let decoded = try JSONDecoder().decode(Host.self, from: data)
        XCTAssertEqual(decoded, h)
    }
}
