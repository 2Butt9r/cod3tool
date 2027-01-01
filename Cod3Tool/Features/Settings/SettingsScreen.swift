// SettingsScreen.swift
// 設定畫面（Phase 8，rules.md §4.5）：外觀 / 視窗 / 鍵盤 / 預覽 /
// 連線與帳號 / 進階。入口：主畫面設定按鍵 + 抽屜左下角（旁邊顯示電腦名）。

import SwiftUI
import Cod3ToolCore

struct SettingsScreen: View {
    /// Server-confirmed unbind (same path as the host list swipe action).
    /// Returns true when the request was sent; nil falls back to removing
    /// the local pairing only (e.g. opened from inside a session).
    var onUnbind: ((Host) -> Bool)? = nil
    @State private var theme: AppTheme = AppearanceSettingsStore.load()
    @State private var fileSizeLimitKBText: String = ""
    @State private var chunkSizeKBText: String = ""
    @State private var editorSavedMessage: String?
    @State private var editorFontPercent: Int = EditorFontSettings.loadPercent()
    @State private var terminalFontPercent: Int = TerminalFontSettings.loadPercent()
    @State private var hapticsEnabled: Bool = KeyboardSettingsStore.load().hapticsEnabled
    @State private var allowExternalResources: Bool = PreviewSettingsStore.loadAllowExternalResources()
    @StateObject private var github = GitHubDeviceFlow()
    @State private var pairedHosts: [Host] = PairedHostStore().load()
    @State private var unbindTarget: Host?
    @State private var unbindMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("外觀") {
                    Picker("主題", selection: $theme) {
                        ForEach(AppTheme.allCases) { t in
                            Text(t.label).tag(t)
                        }
                    }
                    .onChange(of: theme) { _, newValue in
                        AppearanceSettingsStore.save(newValue)
                    }
                }
                Section {
                    fontRow(title: "編輯器字體大小", percent: $editorFontPercent,
                            min: EditorFontSettings.minPercent, max: EditorFontSettings.maxPercent,
                            decrease: { EditorFontSettings.decrease($0) },
                            increase: { EditorFontSettings.increase($0) },
                            save: { EditorFontSettings.savePercent($0) })
                    fontRow(title: "Terminal 字體大小", percent: $terminalFontPercent,
                            min: TerminalFontSettings.minPercent, max: TerminalFontSettings.maxPercent,
                            decrease: { TerminalFontSettings.decrease($0) },
                            increase: { TerminalFontSettings.increase($0) },
                            save: { TerminalFontSettings.savePercent($0) })
                } header: {
                    Text("視窗")
                } footer: {
                    Text("100% = 14 pt，按一次變 10%，範圍 70%–200%。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("鍵盤") {
                    Toggle("按鍵震動", isOn: $hapticsEnabled)
                        .onChange(of: hapticsEnabled) { _, newValue in
                            KeyboardSettingsStore.save(KeyboardSettings(hapticsEnabled: newValue))
                        }
                }
                Section {
                    TextField("檔案大小上限（KB）", text: $fileSizeLimitKBText)
                        .keyboardType(.numberPad)
                    TextField("分段編輯一段大小（KB）", text: $chunkSizeKBText)
                        .keyboardType(.numberPad)
                    Button("儲存檔案大小設定") { saveEditorSettings() }
                    if let editorSavedMessage {
                        Text(editorSavedMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Toggle("預覽外部資源（CSS／圖片／JS）", isOn: $allowExternalResources)
                        .onChange(of: allowExternalResources) { _, newValue in
                            PreviewSettingsStore.saveAllowExternalResources(newValue)
                        }
                } header: {
                    Text("預覽")
                } footer: {
                    Text("超過上限的檔案會先警告、預設以唯讀預覽打開；可選擇分段編輯模式。預設上限 1024 KB，一段 256 KB。預覽外部資源預設關閉；打開後全部允許，但沙箱隔離維持。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section {

                    githubRow
                    if pairedHosts.isEmpty {
                        Text("還沒有已配對電腦")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(pairedHosts) { host in
                            HStack {
                                Label(host.name, systemImage: "desktopcomputer")
                                Spacer()
                                Button("解除綁定", role: .destructive) {
                                    unbindTarget = host
                                }
                                .font(.footnote)
                            }
                        }
                    }
                    if let unbindMessage {
                        Text(unbindMessage)
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                } header: {
                    Text("連線與帳號")
                } footer: {
                    Text("解除綁定會通知伺服器，解除後這台電腦立刻不能再連線。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("進階") {
                    NavigationLink {
                        AdvancedSettingsScreen()
                    } label: {
                        Label("手動 SSH 連線", systemImage: "terminal")
                    }
                }
            }
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
            .preferredColorScheme(theme.colorScheme)
            .onAppear {
                let s = EditorSettingsStore.load()
                fileSizeLimitKBText = String(s.fileSizeLimitKB)
                chunkSizeKBText = String(s.chunkSizeKB)
                theme = AppearanceSettingsStore.load()
                editorFontPercent = EditorFontSettings.loadPercent()
                terminalFontPercent = TerminalFontSettings.loadPercent()
                hapticsEnabled = KeyboardSettingsStore.load().hapticsEnabled
                allowExternalResources = PreviewSettingsStore.loadAllowExternalResources()
                pairedHosts = PairedHostStore().load()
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
                        if let onUnbind {
                            // Same as host list: server ack removes it for
                            // good; offline keeps the row and says why.
                            if onUnbind(host) {
                                pairedHosts.removeAll { $0.id == host.id }
                                unbindMessage = nil
                            } else {
                                unbindMessage = "目前離線，無法解除綁定，請連上伺服器後再試。"
                            }
                        } else {
                            PairedHostStore().remove(id: host.id)
                            pairedHosts = PairedHostStore().load()
                        }
                        unbindTarget = nil
                    }
                }
                Button("取消", role: .cancel) { unbindTarget = nil }
            } message: {
                Text("解除後這台電腦會立刻不能再連線。")
            }
        }
    }

    @ViewBuilder
    private var githubRow: some View {
        switch github.state {
        case .notConfigured:
            VStack(alignment: .leading, spacing: 4) {
                Label("GitHub 登入", systemImage: "person.crop.circle")
                Text("裝置碼登入尚未設定完成，設定好後就能在這裡登入 GitHub 看 Actions。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        case .idle:
            Button {
                github.start()
            } label: {
                Label("用裝置碼登入 GitHub", systemImage: "person.crop.circle.badge.plus")
            }
        case .waiting(let userCode, let url):
            VStack(alignment: .leading, spacing: 4) {
                Text("在瀏覽器打開 \(url)，輸入這組碼：")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text(userCode)
                    .font(.title3.monospaced().bold())
                    .textSelection(.enabled)
                HStack(spacing: 6) {
                    ProgressView()
                    Text("等待授權中…").font(.footnote)
                }
            }
        case .signedIn(let login):
            HStack {
                Label(login, systemImage: "person.crop.circle.fill")
                Spacer()
                Button("登出", role: .destructive) { github.signOut() }
                    .font(.footnote)
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 4) {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("再試一次") { github.start() }
            }
        }
    }

    private func fontRow(title: String, percent: Binding<Int>, min: Int, max: Int,
                         decrease: @escaping (Int) -> Int,
                         increase: @escaping (Int) -> Int,
                         save: @escaping (Int) -> Void) -> some View {
        HStack {
            Text(title)
            Spacer()
            Button {
                percent.wrappedValue = decrease(percent.wrappedValue)
                save(percent.wrappedValue)
            } label: {
                Image(systemName: "minus.circle.fill")
            }
            .disabled(percent.wrappedValue <= min)
            .frame(minWidth: 44, minHeight: 44)
            .accessibilityLabel("\(title)變小")
            Text("\(percent.wrappedValue)%")
                .monospacedDigit()
                .frame(minWidth: 44, alignment: .center)
            Button {
                percent.wrappedValue = increase(percent.wrappedValue)
                save(percent.wrappedValue)
            } label: {
                Image(systemName: "plus.circle.fill")
            }
            .disabled(percent.wrappedValue >= max)
            .frame(minWidth: 44, minHeight: 44)
            .accessibilityLabel("\(title)變大")
        }
    }

    private func saveEditorSettings() {
        let current = EditorSettingsStore.load()
        let limit = Int(fileSizeLimitKBText.trimmingCharacters(in: .whitespaces)) ?? current.fileSizeLimitKB
        let chunk = Int(chunkSizeKBText.trimmingCharacters(in: .whitespaces)) ?? current.chunkSizeKB
        EditorSettingsStore.save(EditorSettings(
            fileSizeLimitKB: limit > 0 ? limit : EditorSettings.defaultFileSizeLimitKB,
            chunkSizeKB: chunk > 0 ? chunk : EditorSettings.defaultChunkSizeKB
        ))
        editorSavedMessage = "已儲存"
    }
}

#Preview {
    SettingsScreen()
}
