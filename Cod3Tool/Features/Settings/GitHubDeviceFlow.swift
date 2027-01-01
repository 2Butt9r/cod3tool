// GitHubDeviceFlow.swift
// GitHub 裝置碼登入（Butter 2027-01-01 決定用 Device Flow，
// 2027-01-02 已註冊 OAuth App 並提供 Client ID）。
// Client ID 是公開識別碼，可進 code；Device Flow 不需要 client secret。
// Token 存 Keychain（沿用 PairingService 的 KeychainStore），登出刪除。

import Foundation

enum GitHubAuthConfig {
    /// Butter 註冊的 OAuth App Client ID（公開識別碼，非 secret）。
    static let clientID = "Ov23liqJN0TdUwH5a42h"
    static let scope = "repo workflow"
    static var isConfigured: Bool { !clientID.isEmpty }
}

@MainActor
final class GitHubDeviceFlow: ObservableObject {
    enum State: Equatable {
        case notConfigured
        case idle
        case waiting(userCode: String, verificationURL: String)
        case signedIn(login: String)
        case failed(String)
    }

    @Published private(set) var state: State
    private let keychain = KeychainStore()
    private static let service = "com.butt9r.cod3tool.github"
    private static let tokenAccount = "github.token"
    private static let loginAccount = "github.login"

    private func loadString(_ account: String) -> String? {
        Self.loadString(account, keychain: keychain)
    }

    nonisolated private static func loadString(_ account: String, keychain: KeychainStore) -> String? {
        guard let data = try? keychain.read(service: service, account: account) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    init() {
        if !GitHubAuthConfig.isConfigured {
            state = .notConfigured
        } else if let login = Self.loadString(Self.loginAccount, keychain: KeychainStore()),
                  !login.isEmpty,
                  Self.loadString(Self.tokenAccount, keychain: KeychainStore())?.isEmpty == false {
            state = .signedIn(login: login)
        } else {
            state = .idle
        }
    }

    var token: String? {
        guard GitHubAuthConfig.isConfigured else { return nil }
        return loadString(Self.tokenAccount)
    }

    /// Token for API callers outside the settings screen (Actions).
    nonisolated static func storedToken() -> String? {
        guard GitHubAuthConfig.isConfigured else { return nil }
        let value = loadString(tokenAccount, keychain: KeychainStore())
        return (value?.isEmpty == false) ? value : nil
    }

    /// 開始裝置碼流程：取得 user_code 後輪詢 token（interval 依 GitHub 回應）。
    func start() {
        guard GitHubAuthConfig.isConfigured else {
            state = .notConfigured
            return
        }
        Task { await runFlow() }
    }

    func signOut() {
        try? keychain.delete(service: Self.service, account: Self.tokenAccount)
        try? keychain.delete(service: Self.service, account: Self.loginAccount)
        state = GitHubAuthConfig.isConfigured ? .idle : .notConfigured
    }

    private func runFlow() async {
        do {
            let device = try await requestDeviceCode()
            state = .waiting(userCode: device.userCode, verificationURL: device.verificationURL)
            let token = try await pollForToken(deviceCode: device.deviceCode, interval: device.interval)
            let login = try await fetchLogin(token: token)
            try keychain.save(data: Data(token.utf8), service: Self.service, account: Self.tokenAccount)
            try keychain.save(data: Data(login.utf8), service: Self.service, account: Self.loginAccount)
            state = .signedIn(login: login)
        } catch {
            state = .failed("GitHub 登入失敗，請確認網路後再試一次。")
        }
    }

    private struct DeviceCode {
        var deviceCode: String
        var userCode: String
        var verificationURL: String
        var interval: Int
    }

    private func postForm(_ url: String, _ fields: [String: String]) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: url)!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = fields
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? $0.value)" }
            .joined(separator: "&")
            .data(using: .utf8)
        let (data, _) = try await URLSession.shared.data(for: request)
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    private func requestDeviceCode() async throws -> DeviceCode {
        let json = try await postForm(
            "https://github.com/login/device/code",
            ["client_id": GitHubAuthConfig.clientID, "scope": GitHubAuthConfig.scope])
        guard let deviceCode = json["device_code"] as? String,
              let userCode = json["user_code"] as? String else {
            throw URLError(.badServerResponse)
        }
        return DeviceCode(
            deviceCode: deviceCode,
            userCode: userCode,
            verificationURL: json["verification_uri"] as? String ?? "https://github.com/login/device",
            interval: json["interval"] as? Int ?? 5)
    }

    private func pollForToken(deviceCode: String, interval: Int) async throws -> String {
        var wait = max(interval, 5)
        for _ in 0..<180 {
            try await Task.sleep(nanoseconds: UInt64(wait) * 1_000_000_000)
            let json = try await postForm(
                "https://github.com/login/oauth/access_token",
                ["client_id": GitHubAuthConfig.clientID,
                 "device_code": deviceCode,
                 "grant_type": "urn:ietf:params:oauth:grant-type:device_code"])
            if let token = json["access_token"] as? String { return token }
            switch json["error"] as? String {
            case "authorization_pending": continue
            case "slow_down": wait += 5
            default: throw URLError(.userAuthenticationRequired)
            }
        }
        throw URLError(.timedOut)
    }

    private func fetchLogin(token: String) async throws -> String {
        var request = URLRequest(url: URL(string: "https://api.github.com/user")!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, _) = try await URLSession.shared.data(for: request)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard let login = json?["login"] as? String else { throw URLError(.badServerResponse) }
        return login
    }
}
