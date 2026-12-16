// SessionScreen.swift
// Post-connection session (todo: 主畫面流程 2/2).
//
// Flow: relay is already open (HostsScreen confirmed pairing) -> open the
// SSH/SFTP stack over the relay -> show the workspace folder picker ->
// the chosen folder becomes the workspace root and the session screen
// anchors on it.

import SwiftUI
import Combine
import Cod3ToolCore
import Cod3ToolSSH

struct SessionScreen: View {
    let host: Host
    let relay: RelayClient
    let onDisconnect: () -> Void

    @StateObject private var vm: SessionViewModel

    init(host: Host, relay: RelayClient, onDisconnect: @escaping () -> Void) {
        self.host = host
        self.relay = relay
        self.onDisconnect = onDisconnect
        _vm = StateObject(wrappedValue: SessionViewModel(hostId: host.id, hostName: host.name, relay: relay))
    }

    var body: some View {
        Group {
            switch vm.phase {
            case .connecting:
                VStack(spacing: 16) {
                    ProgressView()
                    Text("正在連線到 \(host.name)…")
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 64)
            case .failed(let message):
                failureView(message)
            case .pickFolder:
                if let picker = vm.picker {
                    FolderPickerScreen(vm: picker, hostName: host.name)
                }
            case .ready(let root):
                sessionView(root: root)
            }
        }
        .navigationTitle(host.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if vm.phase == .connecting {
                vm.start()
            }
        }
        .onDisappear {
            // Popped without an explicit disconnect: tear the SSH stack down.
            vm.disconnect()
        }
    }

    // MARK: - Connected session

    private func sessionView(root: String) -> some View {
        VStack(spacing: 16) {
            HStack(spacing: 8) {
                Circle().fill(.green).frame(width: 10, height: 10)
                Text("已連線到 \(host.name)")
                    .font(.headline)
            }
            if !host.os.isEmpty {
                Text(host.version.isEmpty ? host.os : "\(host.os) \(host.version)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("工作資料夾")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(root)
                    .font(.body)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal)
            Spacer()
            Button {
                vm.disconnect()
                onDisconnect()
            } label: {
                Label("斷開連線", systemImage: "xmark.circle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .padding(.horizontal)
        }
        .padding(.top, 32)
    }

    // MARK: - Failure

    private func failureView(_ info: ConnectionErrorInfo) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "wifi.exclamationmark")
                .font(.largeTitle)
                .foregroundStyle(.orange)
            Text(info.headline)
                .font(.headline)
                .multilineTextAlignment(.center)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(info.suggestions.enumerated()), id: \.offset) { _, suggestion in
                    HStack(alignment: .top, spacing: 6) {
                        Text("•")
                            .foregroundStyle(.secondary)
                        Text(suggestion)
                            .foregroundStyle(.secondary)
                    }
                    .font(.subheadline)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
            HStack(spacing: 12) {
                Button {
                    vm.retry()
                } label: {
                    Label("重試", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                Button("返回") { onDisconnect() }
                    .buttonStyle(.bordered)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Session view model

@MainActor
final class SessionViewModel: ObservableObject {
    enum Phase: Equatable {
        case connecting
        case failed(ConnectionErrorInfo)
        case pickFolder
        case ready(String) // workspace root
    }

    @Published private(set) var phase: Phase = .connecting
    @Published private(set) var picker: FolderPickerViewModel?

    private let hostId: String
    private let hostName: String
    private let relay: RelayClient
    private let store = WorkspaceStore()
    private var service: SSHSessionService?
    private var started = false

    init(hostId: String, hostName: String, relay: RelayClient) {
        self.hostId = hostId
        self.hostName = hostName
        self.relay = relay
    }

    func start() {
        guard !started else { return }
        started = true
        Task {
            do {
                let service = try SSHSessionService(
                    relayClient: relay,
                    keyProvider: LocalDeviceKeyProvider()
                )
                self.service = service
                service.transport.onLifecycle = { [weak self] event in
                    Task { @MainActor in
                        guard let self else { return }
                        if case .failed(let error) = event {
                            // A relay failure after we reached a stable
                            // phase drops the session; the user goes back
                            // to the host list. 人話錯誤 + 建議 + 重試。
                            if case .ready = self.phase {
                                self.phase = .failed(ConnectionErrors.relayDropped(error, computerName: hostName))
                            }
                        }
                    }
                }
                try await service.start()
                guard let sftp = service.sftp else {
                    throw SSHSessionService.SSHSessionError.setup("SFTP 通道未開啟")
                }
                let startPath = store.lastRoot(hostId: hostId) ?? "/"
                let picker = FolderPickerViewModel(
                    engine: sftp,
                    store: store,
                    hostId: hostId,
                    startPath: startPath
                )
                picker.onSelect = { [weak self] path in
                    self?.phase = .ready(path)
                }
                self.picker = picker
                self.phase = .pickFolder
                picker.loadCurrent()
            } catch {
                // 人話錯誤：先中文說連不上，再列具體建議。
                self.phase = .failed(ConnectionErrors.relayFailed(error, computerName: hostName))
            }
        }
    }

    /// 重試：重跑 SSH/SFTP 建立流程。
    func retry() {
        disconnect()
        started = false
        phase = .connecting
        start()
    }

    func disconnect() {
        guard let service else { return }
        Task { await service.close() }
        self.service = nil
    }
}

#Preview {
    NavigationStack {
        SessionScreen(
            host: Host(id: "demo", name: "我的電腦", os: "Windows 11"),
            relay: RelayClient(url: URL(string: "wss://example.invalid/relay")!),
            onDisconnect: {}
        )
    }
}

