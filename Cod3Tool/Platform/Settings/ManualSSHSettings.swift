// ManualSSHSettings.swift
// Persistence for the advanced "manual SSH fallback" connection details
// (host / port / account). This is an advanced feature hidden behind
// Settings → Advanced and is NOT part of the default pairing flow
// (rules.md §4.5: 手動 SSH 連線只留給進階使用者，藏在設定 → 進階裡).

import Foundation

/// The user-entered manual SSH fallback connection details.
///
/// Deliberately separate from the relay/pairing flow: it is an advanced
/// escape hatch for users who want to point the app at a host directly.
struct ManualSSHSettings {
    /// Remote host name or IP address.
    var host: String
    /// Remote SSH port (22 when unset).
    var port: Int
    /// Remote account / username.
    var account: String

    /// Whether the settings describe a usable connection (host + account set).
    var isComplete: Bool {
        !host.trimmingCharacters(in: .whitespaces).isEmpty
            && !account.trimmingCharacters(in: .whitespaces).isEmpty
    }
}

/// Loads and saves `ManualSSHSettings` in UserDefaults so they survive restarts.
enum ManualSSHSettingsStore {
    private enum Keys {
        static let host = "manualSSH.host"
        static let port = "manualSSH.port"
        static let account = "manualSSH.account"
    }

    /// The currently stored manual SSH settings (empty defaults if none set).
    static func load() -> ManualSSHSettings {
        let d = UserDefaults.standard
        let storedPort = d.integer(forKey: Keys.port)
        return ManualSSHSettings(
            host: d.string(forKey: Keys.host) ?? "",
            port: storedPort == 0 ? 22 : storedPort,
            account: d.string(forKey: Keys.account) ?? ""
        )
    }

    /// Persists the given manual SSH settings to UserDefaults.
    static func save(_ settings: ManualSSHSettings) {
        let d = UserDefaults.standard
        d.set(settings.host, forKey: Keys.host)
        d.set(settings.port, forKey: Keys.port)
        d.set(settings.account, forKey: Keys.account)
    }
}