// PairingTokenStore.swift
// A minimal, temporary store for the most recent pairing result.
//
// This satisfies the "approved 存 token" step of the pairing screen (todo:
// iPhone 配對流程 2/3). It is intentionally simple (UserDefaults + JSON). The
// full Keychain-backed `PairingService` (todo: PairingService 2/2) will replace
// this with secure storage, host-key binding, and unbind support.

import Foundation
import Cod3ToolCore

struct PairingTokenStore {
    /// A single stored pairing result.
    struct Entry: Codable, Equatable {
        let token: String
        let computerDeviceId: String
        let phoneId: String
        let pairedAt: Date
    }

    private let defaults: UserDefaults
    private let key = "cod3tool.pairing.current"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Persist a successful pairing result.
    func save(_ result: PairingResult, phoneId: String) {
        guard result.ok, let token = result.pairingToken else { return }
        let entry = Entry(
            token: token,
            computerDeviceId: result.computerDeviceId ?? "",
            phoneId: phoneId,
            pairedAt: Date()
        )
        if let data = try? JSONEncoder().encode(entry) {
            defaults.set(data, forKey: key)
        }
    }

    /// Load the most recent pairing result, if any.
    func load() -> Entry? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(Entry.self, from: data)
    }

    /// Remove the stored pairing result.
    func clear() {
        defaults.removeObject(forKey: key)
    }
}