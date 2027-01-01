// HostsScreen.swift
// The main screen (todo: 主畫面流程 1/2).
//
// Shows every paired computer with its online state (green dot = online).
// Tapping a row connects to that computer directly — no pairing, no
// confirmation — and pushes the session screen once the relay opens.
// The toolbar offers 新增電腦 (pairing entry) and 設定 (settings entry).
// Swiping a row offers 解除綁定; once the server acks, the row is gone
// and the computer can no longer be connected to.

import SwiftUI
import Cod3ToolCore

struct HostsScreen: View {
    @StateObject private var vm = HostsViewModel()
    @State private var showPairing = false
    @State private var showSettings = false
    @State private var unbindTarget: Host?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if vm.hosts.isEmpty {
                emptyState
            } else {
                list
            }
        }
        .navigationTitle("我的電腦")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    showPairing = true
                } label: {
                    Label("新增電腦", systemImage: "plus")
                }
                Button {
                    showSettings = true
                } label: {
                    Label("設定", systemImage: "gearshape")
                }
            }
        }
        .sheet(isPresented: $showPairing, onDismiss: { vm.reload() }) {
            PairingScreen()
        }
        .sheet(isPresented: $showSettings, onDismiss: { vm.reload() }) {
            SettingsScreen(onUnbind: { vm.unbind($0) })
        }
        .navigationDestination(item: $vm.connectedHost) { host in
            if let relay = vm.relay {
                SessionScreen(host: host, relay: relay,
                              initialFile: vm.pendingOpenFile?.hostId == host.id ? vm.pendingOpenFile : nil) {
                    vm.disconnectRelay(hostId: host.id)
                    vm.connectedHost = nil
                    vm.pendingOpenFile = nil
                }
            } else {
                Text("連線已中斷")
            }
        }
        .confirmationDialog(
            "解除綁定「\(unbindTarget?.name ?? "")」？",
            isPresented: Binding(
                get: { unbindTarget != nil },
                set: { if !$0 { unbindTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("解除綁定", role: .destructive) {
                if let host = unbindTarget {
                    vm.unbind(host)
                    unbindTarget = nil
                }
            }
            Button("取消", role: .cancel) { unbindTarget = nil }
        } message: {
            Text("解除後這台電腦會立刻從列表消失，之後不能再連線。")
        }
        .safeAreaInset(edge: .bottom) {
            connectionFooter
        }
        .overlay(alignment: .top) {
            if let banner = vm.banner {
                VStack(alignment: .leading, spacing: 4) {
                    Text(banner)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ForEach(Array((vm.bannerSuggestions ?? []).enumerated()), id: \.offset) { _, suggestion in
                        Text("• \(suggestion)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.top, 4)
            }
        }
        .onAppear { vm.connect() }
        .onDisappear { vm.disconnect() }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                vm.appEnteredForeground()
            case .background:
                vm.appEnteredBackground()
            default:
                break
            }
        }
    }

    // MARK: - Empty state

    private var emptyState: some View {
        ContentUnavailableView {
            Label("還沒有配對電腦", systemImage: "desktopcomputer")
        } description: {
            Text("點右上角「新增電腦」，用 QR 碼或數字碼配對第一台電腦。")
        } actions: {
            Button("配對電腦") { showPairing = true }
                .buttonStyle(.borderedProminent)
        }
    }

    // MARK: - List

    private var sortedHosts: [Host] {
        let recent = RecentFilesStore.recentHostIds()
        return vm.hosts.sorted { a, b in
            let ia = recent.firstIndex(of: a.id) ?? Int.max
            let ib = recent.firstIndex(of: b.id) ?? Int.max
            return ia != ib ? ia < ib : a.name < b.name
        }
    }

    private var list: some View {
        List {
            let recentFiles = RecentFilesStore.files()
            if !recentFiles.isEmpty {
                Section("最近開啟") {
                    ForEach(recentFiles.prefix(5)) { file in
                        Button {
                            if let host = vm.hosts.first(where: { $0.id == file.hostId }) {
                                vm.connect(to: host, openFile: file)
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Label(file.name, systemImage: "doc")
                                Text(file.path)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .accessibilityLabel("重新開啟 \(file.name)")
                        .accessibilityHint(file.path)
                    }
                }
            }
            Section("電腦") {
            ForEach(sortedHosts) { host in
                HostRow(
                    host: host,
                    isConnecting: vm.connectingHostId == host.id || vm.reconnectingHostId == host.id,
                    isConnected: vm.connectedHostId == host.id,
                    onDisconnect: { vm.disconnectRelay(hostId: host.id) }
                )
                .contentShape(Rectangle())
                .onTapGesture { vm.connect(to: host) }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) {
                        unbindTarget = host
                    } label: {
                        Label("解除綁定", systemImage: "link.badge.plus")
                    }
                }
            }
            }
        }
        .listStyle(.insetGrouped)
    }

    // MARK: - Connection footer

    @ViewBuilder
    private var connectionFooter: some View {
        switch vm.connection {
        case .connecting:
            HStack(spacing: 6) {
                ProgressView()
                Text("正在連線到伺服器…")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.horizontal)
            .padding(.vertical, 6)
        case .connected:
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Circle().fill(.green).frame(width: 8, height: 8)
                    Text("已連線到伺服器")
                }
                if let hint = vm.reconnectHint {
                    Text(hint)
                        .font(.caption2)
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.horizontal)
            .padding(.vertical, 6)
        case .reconnecting:
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    ProgressView()
                    Text("重新連線中")
                }
                if let hint = vm.reconnectHint {
                    Text(hint)
                        .font(.caption2)
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.horizontal)
            .padding(.vertical, 6)
        case .disconnected(let reason):
            HStack(spacing: 8) {
                Circle().fill(.gray).frame(width: 8, height: 8)
                Text(reason).lineLimit(1)
                Spacer()
                Button("重新連線") { vm.connect() }
                    .font(.footnote)
                    .buttonStyle(.bordered)
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.horizontal)
            .padding(.vertical, 6)
        }
    }
}

// MARK: - Row

private struct HostRow: View {
    let host: Host
    let isConnecting: Bool
    let isConnected: Bool
    let onDisconnect: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(host.online ? Color.green : Color.gray)
                .frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(host.name)
                    .font(.body)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if isConnecting {
                ProgressView()
            } else if isConnected {
                HStack(spacing: 8) {
                    Label("已連線", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                    Button("斷開", action: onDisconnect)
                        .font(.caption)
                        .buttonStyle(.bordered)
                }
            }
        }
        .padding(.vertical, 4)
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(host.name)，\(subtitle)\(isConnected ? "，已連線" : "")")
        .accessibilityHint("點兩下連線，左滑解除綁定")
    }

    private var subtitle: String {
        if host.online { return "上線中" }
        if let seen = host.lastSeen {
            return "離線，最後上線 \(seen.formatted(.relative(presentation: .named)))"
        }
        return "離線"
    }
}