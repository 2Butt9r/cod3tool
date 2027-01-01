// SessionManager.swift
// @Observable session state for the main UI (todo: SessionManager).
//
// Owns the paired-computer list, the signaling connection, and the relay
// channel. Views observe its state (hosts / connectionState / channel /
// connectedHost) and call connect/disconnect here — they never open a
// socket themselves. All traffic goes through the Taiwan FRP relay
// (WSS only, no plaintext).

import Foundation
import Observation
import Cod3ToolCore

@MainActor
@Observable
final class SessionManager {
    /// 目前連線狀態：未連 / 連線中 / 已連 / 重新連線中
    enum ConnectionState: Equatable {
        case disconnected   // 未連
        case connecting     // 連線中
        case connected      // 已連
        case reconnecting   // 重新連線中
    }

    /// 目前通道。目前只有 Taiwan FRP 中繼（WSS，無明文）。
    enum Channel: Equatable {
        case taiwanFRPRelay
        var displayName: String { "Taiwan FRP 中繼" }
    }

    // MARK: - Observable state

    /// 已配對電腦列表（本地 store 為底，伺服器 roster / status 更新）。
    private(set) var hosts: [Host] = []
    /// 訊號連線狀態（驅動 UI 狀態列）。
    private(set) var connectionState: ConnectionState = .disconnected
    /// 目前通道。
    let channel: Channel = .taiwanFRPRelay
    /// 已連上 relay 的電腦（nil = 沒有資料通道）。
    private(set) var connectedHost: Host?
    /// 正在開 relay 的電腦 id（nil = 沒有進行中）。
    private(set) var connectingHostId: String?
    /// 使用者訊息（連不上時顯示原因，不假裝連上）。
    private(set) var banner: String?

    // MARK: - Dependencies

    let phoneId: String
    private let store: PairedHostStore
    private var signaling: SignalingClient?
    private var relay: RelayClient?
    private var wantsConnected = false
    private var reconnectTask: Task<Void, Never>?

    init(phoneId: String = PhoneIdentity.deviceId,
         store: PairedHostStore = PairedHostStore()) {
        self.phoneId = phoneId
        self.store = store
        self.hosts = store.load()
    }

    // MARK: - Signaling lifecycle

    /// 開啟（或重開）訊號連線並請求 roster。
    func connect() {
        wantsConnected = true
        guard signaling == nil else { return }
        if connectionState == .disconnected {
            connectionState = .connecting
        }
        let client = SignalingClient(url: Cod3ToolEndpoint.signalingURL, certPin: CertPinStore().pin)
        signaling = client
        Task {
            await client.setOnEvent { [weak self] event in
                Task { @MainActor in self?.handle(event) }
            }
            await client.connect()
            do {
                try await client.send(WireMessage(
                    type: .phoneHello,
                    deviceId: phoneId,
                    payload: .phoneHello(PhoneHello(phoneId: phoneId))
                ))
            } catch {
                // The .failed event surfaces the Chinese error.
            }
        }
    }

    /// 關閉訊號連線與任何已開的 relay。
    func disconnect() {
        wantsConnected = false
        reconnectTask?.cancel()
        reconnectTask = nil
        if let client = signaling {
            Task { await client.close() }
        }
        signaling = nil
        connectionState = .disconnected
        closeRelay()
    }

    // MARK: - Relay（資料通道）

    /// 為已配對電腦開 relay（點一下即連，不需確認）。
    func connectTo(_ host: Host) {
        guard connectingHostId == nil, connectedHost?.id != host.id else { return }
        guard let token = store.token(for: host.id) else {
            banner = "找不到配對憑證，請重新配對"
            return
        }
        connectingHostId = host.id
        let client = RelayClient(url: Cod3ToolEndpoint.relayURL(token: token), certPin: CertPinStore().pin)
        relay = client
        Task {
            await client.setOnEvent { [weak self] event in
                Task { @MainActor in self?.handleRelay(hostId: host.id, event: event) }
            }
            await client.connect()
        }
    }

    /// 關閉指定電腦的 relay 通道。
    func disconnectRelay(hostId: String) {
        guard connectedHost?.id == hostId else { return }
        closeRelay()
    }

    private func closeRelay() {
        if let client = relay {
            Task { await client.close() }
        }
        relay = nil
        connectedHost = nil
        connectingHostId = nil
    }

    // MARK: - Unbind

    /// 解除綁定；伺服器 ack 後該電腦立刻從列表消失。
    func unbind(_ host: Host) {
        guard let signaling else {
            banner = "尚未連線，無法解除綁定"
            return
        }
        Task {
            do {
                try await signaling.send(WireMessage(
                    type: .unbind,
                    deviceId: phoneId,
                    payload: .unbind(Unbind(phoneId: phoneId, computerDeviceId: host.id))
                ))
            } catch {
                banner = "解除綁定失敗：\(error.localizedDescription)"
            }
        }
    }

    // MARK: - Event handling

    private func handle(_ event: SignalingEvent) {
        switch event {
        case .opened:
            connectionState = .connected
        case .failed(let err):
            signaling = nil
            banner = err.localizedDescription
            scheduleReconnect()
        case .closed:
            signaling = nil
            scheduleReconnect()
        case .message(let msg):
            switch msg.payload {
            case .computers(let payload):
                applyRoster(payload.computers)
            case .status(let status):
                applyStatus(status)
            case .unbindAck(let ack):
                if ack.ok {
                    removeHost(ack.computerDeviceId ?? "", banner: "已解除綁定")
                } else {
                    banner = ack.reason ?? "解除綁定失敗"
                }
            case .error(let err):
                banner = err.message
            default:
                break
            }
        }
    }

    /// 非主動關閉時進入「重新連線中」，3 秒後重試。
    private func scheduleReconnect() {
        guard wantsConnected else {
            connectionState = .disconnected
            return
        }
        connectionState = .reconnecting
        guard reconnectTask == nil else { return }
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard let self, !Task.isCancelled, self.wantsConnected else { return }
            self.reconnectTask = nil
            self.connect()
        }
    }

    private func applyRoster(_ computers: [ComputerInfo]) {
        hosts = computers.map {
            Host(id: $0.deviceId, name: $0.name, online: $0.online)
        }.sorted { $0.name < $1.name }
        for h in hosts { store.update(h) }
    }

    private func applyStatus(_ status: Status) {
        guard let i = hosts.firstIndex(where: { $0.id == status.computerDeviceId }) else { return }
        hosts[i].online = status.online
        if let name = status.name { hosts[i].name = name }
        store.update(hosts[i])
    }

    /// 從列表與 store 移除電腦，並關閉其 relay（解除綁定後立刻不能再連）。
    private func removeHost(_ id: String, banner message: String) {
        store.remove(id: id)
        hosts.removeAll { $0.id == id }
        if connectedHost?.id == id || connectingHostId == id {
            closeRelay()
        }
        self.banner = message
    }

    private func handleRelay(hostId: String, event: RelayEvent) {
        switch event {
        case .opened:
            connectingHostId = nil
            connectedHost = hosts.first { $0.id == hostId }
            banner = "已連線到 \(connectedHost?.name ?? hostId)"
        case .failed(let error):
            connectingHostId = nil
            relay = nil
            if let code = Self.closeCode(of: error), code == 4001 {
                // Token invalid / deleted on the server: pairing removed.
                removeHost(hostId, banner: "配對已失效，請重新配對")
            } else {
                if connectedHost?.id == hostId { connectedHost = nil }
                banner = "連線失敗：\(Self.chineseRelayError(error))"
            }
        case .closed:
            if connectedHost?.id == hostId { connectedHost = nil }
        case .frame:
            break
        }
    }

    /// Extract the WebSocket close code from a receive failure, if present.
    static func closeCode(of error: Error) -> Int? {
        guard let urlError = error as? URLError else { return nil }
        return urlError.userInfo["NSURLErrorWebSocketCloseCode"] as? Int
    }

    /// User-facing Chinese message for a relay failure.
    static func chineseRelayError(_ error: Error) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost:
                return "網路連線中斷，請檢查 Wi-Fi 或行動網路"
            case .timedOut:
                return "連線逾時，請稍後重試"
            case .cannotConnectToHost:
                return "無法連線到伺服器，請確認電腦端有沒有在跑"
            default:
                return "發生錯誤（錯誤碼 \(urlError.code.rawValue)），請稍後重試"
            }
        }
        return "發生未知錯誤，請稍後重試"
    }
}

