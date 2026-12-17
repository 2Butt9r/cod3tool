// Host.swift
// A paired computer as stored on the phone. The host list is the phone's
// "known computers" — persisted (Keychain/UserDefaults in the app target).
// The core only defines the value type; persistence lives in the app.

import Foundation

public struct Host: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String            // the computer's persistent deviceId
    public var name: String
    public var os: String
    public var version: String
    /// The computer's protocol version from the roster (DECISIONS.md §18);
    /// nil when the computer is too old to report one.
    public var protocolVersion: Int?
    public var lastSeen: Date?
    public var online: Bool

    public init(id: String, name: String, os: String = "", version: String = "",
                protocolVersion: Int? = nil, lastSeen: Date? = nil, online: Bool = false) {
        self.id = id
        self.name = name
        self.os = os
        self.version = version
        self.protocolVersion = protocolVersion
        self.lastSeen = lastSeen
        self.online = online
    }
}

/// A minimal persistence abstraction so the core can be tested without
/// Keychain/UserDefaults. The app provides a real implementation.
public protocol HostStore: Sendable {
    func load() throws -> [Host]
    func save(_ hosts: [Host]) throws
    func upsert(_ host: Host) throws
    func remove(id: String) throws
}

/// In-memory store (used by tests and as a fallback).
/// A final class with a lock instead of an actor: the HostStore protocol is
/// synchronous, and an actor's isolated members cannot satisfy a nonisolated
/// protocol without crossing isolation (Swift 6 error). Callers may still
/// `await` these methods harmlessly.
public final class MemoryHostStore: HostStore, @unchecked Sendable {
    private let lock = NSLock()
    private var hosts: [String: Host] = [:]

    public init(existing: [Host] = []) {
        for h in existing { hosts[h.id] = h }
    }

    public func load() throws -> [Host] {
        lock.lock(); defer { lock.unlock() }
        return Array(hosts.values).sorted { $0.name < $1.name }
    }

    public func save(_ hosts: [Host]) throws {
        lock.lock(); defer { lock.unlock() }
        self.hosts = Dictionary(uniqueKeysWithValues: hosts.map { ($0.id, $0) })
    }

    public func upsert(_ host: Host) throws {
        lock.lock(); defer { lock.unlock() }
        hosts[host.id] = host
    }

    public func remove(id: String) throws {
        lock.lock(); defer { lock.unlock() }
        hosts[id] = nil
    }
}
