// PairedHostStore.swift
// Persistent store for the phone's paired-computer list (todo: iPhone 配對流程 3/3).
//
// Each paired computer is stored as a core `Host` together with its relay
// pairing token (UserDefaults + JSON, same minimal approach as
// `PairingTokenStore`). The token is what lets the phone open the relay
// channel directly on tap — no re-pairing, no confirmation ("之後連線不再
// 按確認").
//
// Unbind removes the entry and its token immediately, so the computer can
// no longer be connected to from this phone ("解除綁定後立刻不能再連").

import Foundation
import Cod3ToolCore

struct PairedHostStore {
    /// One persisted pairing: the host record plus its relay token.
    struct Entry: Codable, Equatable {
        let host: Host
        let token: String
    }

    private let defaults: UserDefaults
    private let key = "cod3tool.pairedHosts"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// All paired hosts, sorted by name.
    func load() -> [Host] {
        entries().map(\.host).sorted { $0.name < $1.name }
    }

    /// The relay token for a host, if paired.
    func token(for hostId: String) -> String? {
        entries().first { $0.host.id == hostId }?.token
    }

    /// Insert or replace a host and its token (pairing success / re-pair).
    func upsert(_ host: Host, token: String) {
        var list = entries()
        if let i = list.firstIndex(where: { $0.host.id == host.id }) {
            list[i] = Entry(host: host, token: token)
        } else {
            list.append(Entry(host: host, token: token))
        }
        persist(list)
    }

    /// Update only the host record (name / online / lastSeen), keeping the
    /// existing token. No-op if the host is not paired.
    func update(_ host: Host) {
        var list = entries()
        guard let i = list.firstIndex(where: { $0.host.id == host.id }) else { return }
        list[i].host = host
        persist(list)
    }

    /// Remove a host and its token (unbind).
    func remove(id: String) {
        persist(entries().filter { $0.host.id != id })
    }

    private func entries() -> [Entry] {
        guard let data = defaults.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }

    private func persist(_ list: [Entry]) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        defaults.set(data, forKey: key)
    }
}