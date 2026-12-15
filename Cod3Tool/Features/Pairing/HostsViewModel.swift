// HostsViewModel.swift
// Drives the paired-computer list (todo: iPhone 配對流程 3/3).
//
// Keeps a long-lived signaling connection open: on connect it sends
// `phoneHello`, and the server answers with the per-phone roster
// (`computers`) plus `status` pushes whenever a computer goes
// online / offline.
//
// Tapping a host opens the relay channel directly with the stored pairing
// token — no pairing step, no confirmation ("之後連線不再按確認").
// Unbind sends `unbind`; the moment the server acks, the host and its token
// are removed locally and any open relay is closed, so the computer can no
// longer be connected to ("解除綁定後立刻不能再連"). The server also deletes
// the token, so a stale token can never open a new relay (close 4001).

import Foundation
import Combine
import Cod3ToolCore

@MainActor
final class HostsViewModel: ObservableObject {
    enum ConnectionState: Equatable {
        case connecting
        case connected
        case disconnected(String)
    }

    @Published private(set) var hosts: [Host] = []
    @Published private(set) var connection: ConnectionState = .disconnected("尚未連線")
    @Published private(set) var connectingHostId: String?
    @Published private(set) var connectedHostId: String?
    /// The host whose relay channel is open — drives the push to the
    /// session screen (主畫面流程 1/2: 點電腦開始連線).
    @Published var connectedHost: Host?
    @Published private(set) var banner: String?

    let phoneId: String
    private let store: PairedHostStore
    private var signaling: SignalingClient?
    /// The open relay channel for the host being connected (nil when none).
    /// Read by the session screen to hand the data plane to the SSH stack.
    private(set) var relay: RelayClient?

    init(phoneId: String = PhoneIdentity.deviceId,
         store: PairedHostStore = PairedHostStore()) {
        self.phoneId = phoneId
        self.store = store
        self.hosts = store.load()
    }

    /// Reload the list from the store (e.g. after the pairing sheet is
    /// dismissed and a new computer was added).
    func reload() {
        hosts = store.load()
    }

    // MARK: - Signaling lifecycle

    /// Open (or reopen) the signaling connection and request the roster.
    func connect() {
        guard signaling == nil else { return }
        connection = .connecting
        let client = SignalingClient(url: Cod3ToolEndpoint.signalingURL)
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

    func disconnect() {
        if let client = signaling {
            Task { await client.close() }
        }
        signaling = nil
        connection = .disconnected("已離線")
    }

    private func handle(_ event: SignalingEvent) {
        switch event {
        case .opened:
            connection = .connected
        case .failed(let err):
            connection = .disconnected(err.localizedDescription)
            signaling = nil
        case .closed:
            if case .disconnected("已離線") = connection { break }
            connection = .disconnected("連線已中斷，請重試")
            signaling = nil
        case .message(let msg):
            switch msg.payload {
            case .computers(let payload):
                applyRoster(payload.computers)
            case .status(let status):
                applyStatus(status)
            case .unbindAck(let ack):
                if ack.ok, let id = ack.computerDeviceId {
                    removeHost(id, banner: "已解除綁定：\(hostName(id))")
                }
            case .unbindNotification(let note):
                removeHost(note.computerDeviceId, banner: "已解除綁定：\(hostName(note.computerDeviceId))")
            default:
                break
            }
        }
    }

    // MARK: - Roster / status

    /// Merge a server roster into the local list: refresh name + online for
    /// every host we have a token for.
    private func applyRoster(_ infos: [ComputerInfo]) {
        for info in infos {
            guard store.token(for: info.deviceId) != nil,
                  let i = hosts.firstIndex(where: { $0.id == info.deviceId }) else { continue }
            var h = hosts[i]
            h.name = info.name
            h.online = info.online
            if info.online { h.lastSeen = Date() }
            hosts[i] = h
            store.update(h)
        }
    }

    private func applyStatus(_ status: Status) {
        guard store.token(for: status.computerDeviceId) != nil,
              let i = hosts.firstIndex(where: { $0.id == status.computerDeviceId }) else { return }
        var h = hosts[i]
        h.online = status.online
        if let name = status.name, !name.isEmpty { h.name = name }
        if status.online { h.lastSeen = Date() }
        hosts[i] = h
        store.update(h)
    }

    private func hostName(_ id: String) -> String {
        hosts.first { $0.id == id }?.name ?? id
    }

    // MARK: - Connect / disconnect a computer (no confirmation)

    /// Open the relay channel for a host straight away using its stored
    /// token. No pairing, no confirmation dialog.
    func connect(to host: Host) {
        guard connectedHostId == nil, connectingHostId == nil else { return }
        guard let token = store.token(for: host.id) else {
            removeHost(host.id, banner: "找不到配對憑證，請重新配對")
            return
        }
        connectingHostId = host.id
        let client = RelayClient(url: Cod3ToolEndpoint.relayURL(token: token))
        relay = client
        Task {
            await client.setOnEvent { [weak self] event in
                Task { @MainActor in self?.handleRelay(hostId: host.id, event: event) }
            }
            await client.connect()
        }
    }

    private func handleRelay(hostId: String, event: RelayEvent) {
        switch event {
        case .opened:
            connectingHostId = nil
            connectedHostId = hostId
            connectedHost = hosts.first { $0.id == hostId }
            banner = "已連線到 \(hostName(hostId))"
        case .failed(let error):
            connectingHostId = nil
            if connectedHostId == hostId { connectedHostId = nil }
            relay = nil
            if let code = Self.closeCode(of: error), code == 4001 {
                // Token invalid / deleted on the server: the pairing was
                // removed — drop the host so it can't be connected to.
                removeHost(hostId, banner: "配對已失效，請重新配對")
            } else {
                banner = "連線失敗：\(Self.chineseRelayError(error))"
            }
        case .closed, .frame:
            break
        }
    }

    /// Close the active relay channel (if it belongs to this host).
    func disconnectRelay(hostId: String) {
        guard connectedHostId == hostId else { return }
        if let client = relay {
            Task { await client.close() }
        }
        relay = nil
        connectedHostId = nil
        connectedHost = nil
    }

    // MARK: - Unbind

    /// Unbind a computer. The host is removed the moment the server acks,
    /// and any open relay to it is closed — it can no longer be connected.
    func unbind(_ host: Host) {
        guard let signaling else {
            banner = "目前離線，無法解除綁定"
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

    /// Remove a host from the list and the store, closing its relay if open.
    private func removeHost(_ id: String, banner message: String) {
        store.remove(id: id)
        hosts.removeAll { $0.id == id }
        if connectedHostId == id {
            if let client = relay {
                Task { await client.close() }
            }
            relay = nil
            connectedHostId = nil
        }
        if connectedHost?.id == id { connectedHost = nil }
        if connectingHostId == id { connectingHostId = nil }
        self.banner = message
    }

    // MARK: - Error mapping

    /// Extract the WebSocket close code from a receive failure, if present.
    static func closeCode(of error: Error) -> Int? {
        guard let urlError = error as? URLError else { return nil }
        return urlError.userInfo[NSURLErrorWebSocketCloseCode] as? Int
    }

    /// User-facing Chinese message for a relay failure.
    static func chineseRelayError(_ error: Error) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost:
                return "網路連線已中斷，請檢查 Wi-Fi 或行動網路"
            case .timedOut:
                return "連線逾時，請稍後重試"
            case .cannotConnectToHost:
                return "無法連線到伺服器，請確認電腦端有沒有在跑"
            default:
                return "連線失敗（錯誤碼 \(urlError.code.rawValue)），請稍後重試"
            }
        }
        return "發生未知錯誤，請稍後重試"
    }
}