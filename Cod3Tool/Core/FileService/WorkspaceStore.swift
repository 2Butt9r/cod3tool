// WorkspaceStore.swift
// Per-computer workspace memory (todo: 主畫面流程 2/2): the last chosen
// workspace root plus a short list of recently opened folders, persisted in
// UserDefaults keyed by host id.

import Foundation

public struct WorkspaceStore: Sendable {
    private let defaults: UserDefaults
    private let recentLimit = 8

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private func recentKey(_ hostId: String) -> String { "workspace.recent.\(hostId)" }
    private func lastKey(_ hostId: String) -> String { "workspace.last.\(hostId)" }

    /// Recently opened folders, newest first.
    public func recentFolders(hostId: String) -> [String] {
        defaults.stringArray(forKey: recentKey(hostId)) ?? []
    }

    /// Remember `path` as the most recent workspace for `hostId`
    /// (deduped, newest first, capped at 8).
    public func addRecent(hostId: String, path: String) {
        var list = recentFolders(hostId: hostId).filter { $0 != path }
        list.insert(path, at: 0)
        if list.count > recentLimit {
            list = Array(list.prefix(recentLimit))
        }
        defaults.set(list, forKey: recentKey(hostId))
    }

    public func removeRecent(hostId: String, path: String) {
        let list = recentFolders(hostId: hostId).filter { $0 != path }
        defaults.set(list, forKey: recentKey(hostId))
    }

    /// The workspace root used the last time this computer was opened.
    public func lastRoot(hostId: String) -> String? {
        defaults.string(forKey: lastKey(hostId))
    }

    public func setLastRoot(hostId: String, path: String) {
        defaults.set(path, forKey: lastKey(hostId))
    }
}
