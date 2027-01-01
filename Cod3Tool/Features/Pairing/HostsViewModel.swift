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

// 斷線重連 (todo: 斷線重連): when the signaling or an open relay drops
// (network switch, background → foreground, relay hiccup), the VM keeps
// retrying through the Taiwan FRP relay — 2s → 5s → 10s → 30s, then every
// 30s — as long as the app is in the foreground. While retrying it shows
// 「重新連線中」(never pretends to be connected); after ~30s of consecutive
// failures a concrete hint appears underneath (no popups). Background pauses
// retries; foreground resumes them.

import Foundation
import Combine
import Cod3ToolCore

@MainActor
final class HostsViewModel: ObservableObject {
    enum ConnectionState: Equatable {
        case connecting
        case connected
        case reconnecting          // 重新連線中
        case disconnected(String)
    }

    @Published private(set) var hosts: [Host] = []
    @Published private(set) var connection: ConnectionState = .disconnected("尚未連線")
    @Published private(set) var connectingHostId: String?
    @Published private(set) var connectedHostId: String?
    /// The host whose relay channel is open — drives the push to the
    /// session screen (主畫面流程 1/2: 點電腦開始連線).
    @Published var connectedHost: Host?
    /// Recent file to reopen automatically once its host session is ready.
    @Published var pendingOpenFile: RecentFile?
    @Published private(set) var banner: String?
    /// 具體建議清單，跟著 banner 一起顯示（連線錯誤處理）。
    @Published private(set) var bannerSuggestions: [String]?
    /// Host whose relay is being auto-reopened (row shows a spinner).
    @Published private(set) var reconnectingHostId: String?
    /// Concrete hint shown under 「重新連線中」after ~30s of consecutive
    /// failures (no popups).
    @Published private(set) var reconnectHint: String?

    let phoneId: String
    private let store: PairedHostStore
    private var signaling: SignalingClient?
    /// The open relay channel for the host being connected (nil when none).
    /// Read by the session screen to hand the data plane to the SSH stack.
    private(set) var relay: RelayClient?

    // MARK: - Reconnect state

    /// User asked for a signaling connection (cleared only by disconnect()).
    private var wantsConnected = false
    /// Host whose relay session is open and should be kept alive.
    private var wantedRelayHostId: String?
    private var inForeground = true
    private var reconnectTask: Task<Void, Never>?
    private var reconnectAttempt = 0
    private var relayReconnectTask: Task<Void, Never>?
    private var relayReconnectAttempt = 0
    private var failureStreakStart: Date?
    private var relayStreakStart: Date?
    private var hintTask: Task<Void, Never>?

    /// Concrete suggestions shown after ~30s of consecutive failures.
    static let reconnectHintText =
        "建議：確認電腦有開機、電腦端程式有在跑；檢查手機網路（可切換 Wi-Fi / 行動網路）；確認電腦端防火牆有按「允許」。"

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

    // MARK: - App lifecycle（背景暫停 / 前景繼續）

    func appEnteredBackground() {
        inForeground = false
        reconnectTask?.cancel()
        reconnectTask = nil
        relayReconnectTask?.cancel()
        relayReconnectTask = nil
    }

    func appEnteredForeground() {
        inForeground = true
        if wantsConnected, signaling == nil {
            startReconnect()
        }
        if let id = wantedRelayHostId, relay == nil {
            startRelayReconnect(hostId: id)
        }
    }

    // MARK: - Signaling lifecycle

    /// Open (or reopen) the signaling connection and request the roster.
    func connect() {
        wantsConnected = true
        guard signaling == nil else { return }
        openSignaling(isRetry: false)
    }

    private func openSignaling(isRetry: Bool) {
        connection = isRetry ? .reconnecting : .connecting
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

    func disconnect() {
        wantsConnected = false
        reconnectTask?.cancel()
        reconnectTask = nil
        resetReconnectCounters()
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
            resetReconnectCounters()
        case .failed(let err):
            signaling = nil
            if wantsConnected {
                startReconnect()
            } else {
                // 人話錯誤：先中文說連不上（不丟英文 localizedDescription）。
                connection = .disconnected(ConnectionErrors.signalingFailed(err).headline)
            }
        case .closed:
            signaling = nil
            if wantsConnected {
                startReconnect()
            } else {
                connection = .disconnected("連線已中斷，請重試")
            }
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

    /// 非主動斷線時進入「重新連線中」，依 2s → 5s → 10s → 30s（之後每 30s）
    /// 重試；App 在前景就一直重連，進背景暫停、回前景繼續。
    private func startReconnect() {
        guard wantsConnected, inForeground else { return }
        connection = .reconnecting
        if failureStreakStart == nil {
            failureStreakStart = Date()
            scheduleHint()
        }
        guard reconnectTask == nil else { return }
        let delay = ReconnectSchedule.delay(forAttempt: reconnectAttempt)
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !Task.isCancelled, self.wantsConnected, self.inForeground else { return }
            self.reconnectTask = nil
            self.reconnectAttempt += 1
            self.openSignaling(isRetry: true)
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
            // Keep the last known protocol version (DECISIONS.md §18); the
            // field is omitted on the wire when the computer is too old.
            if let v = info.protocolVersion { h.protocolVersion = v }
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
    func connect(to host: Host, openFile: RecentFile? = nil) {
        pendingOpenFile = openFile
        RecentFilesStore.addHost(host.id)
        guard connectedHostId == nil, connectingHostId == nil else { return }
        guard let token = store.token(for: host.id) else {
            removeHost(host.id, banner: "找不到配對憑證，請重新配對")
            return
        }
        // Version check (DECISIONS.md §18): the computer's protocol version
        // is known and incompatible — do not open the relay, show the
        // plain-Chinese message instead of a generic connection failure.
        if let v = host.protocolVersion, !Cod3ToolProtocol.isCompatible(v) {
            banner = ConnectionErrors.computerTooOld.headline
            bannerSuggestions = ConnectionErrors.computerTooOld.suggestions
            return
        }
        wantedRelayHostId = host.id
        openRelay(hostId: host.id, token: token, isRetry: false)
    }

    private func openRelay(hostId: String, token: String, isRetry: Bool) {
        if isRetry {
            reconnectingHostId = hostId
            banner = "重新連線中（\(hostName(hostId))）"
        } else {
            connectingHostId = hostId
        }
        let client = RelayClient(url: Cod3ToolEndpoint.relayURL(token: token), certPin: CertPinStore().pin)
        relay = client
        Task {
            await client.setOnEvent { [weak self] event in
                Task { @MainActor in self?.handleRelay(hostId: hostId, event: event) }
            }
            await client.connect()
        }
    }

    private func handleRelay(hostId: String, event: RelayEvent) {
        switch event {
        case .opened:
            connectingHostId = nil
            reconnectingHostId = nil
            connectedHostId = hostId
            connectedHost = hosts.first { $0.id == hostId }
            resetRelayReconnectCounters()
            banner = "已連線到 \(hostName(hostId))"
            bannerSuggestions = nil
        case .failed(let error):
            connectingHostId = nil
            relay = nil
            if let code = Self.closeCode(of: error), code == 4001 {
                // Token invalid / deleted on the server: the pairing was
                // removed — drop the host so it can't be connected to.
                if wantedRelayHostId == hostId { wantedRelayHostId = nil }
                removeHost(hostId, banner: "配對已失效，請重新配對")
            } else {
                dropRelayState(hostId: hostId)
                if wantedRelayHostId == hostId {
                    startRelayReconnect(hostId: hostId)
                } else {
                    // 人話錯誤：先中文說連不上，再列具體建議。
                    let info = ConnectionErrors.relayFailed(error, computerName: hostName(hostId))
                    banner = info.headline
                    bannerSuggestions = info.suggestions
                }
            }
        case .closed:
            relay = nil
            dropRelayState(hostId: hostId)
            if wantedRelayHostId == hostId {
                startRelayReconnect(hostId: hostId)
            }
        case .frame:
            break
        }
    }

    /// 工作階段開著（wantedRelayHostId 還在）時，relay 斷了就自動重開，
    /// 間隔 2s → 5s → 10s → 30s（之後每 30s），前景中一直重連。
    private func startRelayReconnect(hostId: String) {
        guard inForeground, store.token(for: hostId) != nil else { return }
        reconnectingHostId = hostId
        if relayStreakStart == nil {
            relayStreakStart = Date()
            scheduleHint()
        }
        guard relayReconnectTask == nil else { return }
        let delay = ReconnectSchedule.delay(forAttempt: relayReconnectAttempt)
        relayReconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !Task.isCancelled, self.inForeground,
                  self.wantedRelayHostId == hostId,
                  let token = self.store.token(for: hostId) else { return }
            self.relayReconnectTask = nil
            self.relayReconnectAttempt += 1
            self.openRelay(hostId: hostId, token: token, isRetry: true)
        }
    }

    /// Stop pretending the relay is open (session screen pops back).
    private func dropRelayState(hostId: String) {
        if connectedHostId == hostId {
            connectedHostId = nil
            connectedHost = nil
        }
        if reconnectingHostId == hostId {
            reconnectingHostId = nil
        }
    }

    /// Close the active relay channel (if it belongs to this host).
    func disconnectRelay(hostId: String) {
        guard connectedHostId == hostId || reconnectingHostId == hostId else { return }
        if wantedRelayHostId == hostId { wantedRelayHostId = nil }
        relayReconnectTask?.cancel()
        relayReconnectTask = nil
        resetRelayReconnectCounters()
        reconnectingHostId = nil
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
    /// Returns true when the unbind request was sent (server ack then
    /// removes the host); false when offline so callers can say why.
    @discardableResult
    func unbind(_ host: Host) -> Bool {
        guard let signaling else {
            banner = "目前離線，無法解除綁定"
            return false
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
        return true
    }

    /// Remove a host from the list and the store, closing its relay if open.
    private func removeHost(_ id: String, banner message: String) {
        store.remove(id: id)
        hosts.removeAll { $0.id == id }
        if wantedRelayHostId == id { wantedRelayHostId = nil }
        relayReconnectTask?.cancel()
        relayReconnectTask = nil
        if connectedHostId == id || reconnectingHostId == id {
            if let client = relay {
                Task { await client.close() }
            }
            relay = nil
            connectedHostId = nil
            reconnectingHostId = nil
        }
        if connectedHost?.id == id { connectedHost = nil }
        if connectingHostId == id { connectingHostId = nil }
        self.banner = message
        self.bannerSuggestions = nil
    }

    // MARK: - Reconnect helpers

    /// Clear signaling-side reconnect state after a successful open.
    private func resetReconnectCounters() {
        reconnectAttempt = 0
        failureStreakStart = nil
        refreshHint()
    }

    /// Clear relay-side reconnect state after a successful open.
    private func resetRelayReconnectCounters() {
        relayReconnectAttempt = 0
        relayStreakStart = nil
        refreshHint()
    }

    /// Once nothing is reconnecting, hide the hint and reset streak timers.
    private func refreshHint() {
        guard connection != .reconnecting, reconnectingHostId == nil else { return }
        reconnectHint = nil
        failureStreakStart = nil
        relayStreakStart = nil
        hintTask?.cancel()
        hintTask = nil
    }

    /// ~30s of consecutive failures → show the concrete hint under
    /// 「重新連線中」(no popups).
    private func scheduleHint() {
        hintTask?.cancel()
        let start = [failureStreakStart, relayStreakStart].compactMap { $0 }.min()
        guard let start else { return }
        let remaining = max(0, ReconnectSchedule.hintAfter - Date().timeIntervalSince(start))
        hintTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            if self.connection == .reconnecting || self.reconnectingHostId != nil {
                self.reconnectHint = Self.reconnectHintText
            }
        }
    }

    // MARK: - Error mapping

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