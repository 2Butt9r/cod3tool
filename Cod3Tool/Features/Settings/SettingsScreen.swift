// SettingsScreen.swift
// Settings entry point (todo: 主畫面流程 1/2 — 主畫面「設定按鍵」).
//
// The full settings content (rules.md §4.5: 外觀 / 視窗 / 鍵盤 / 預覽 /
// 連線與帳號 / 進階) is a separate todo item; this screen is the entry
// point for now and shows the planned sections as placeholders.

import SwiftUI

struct SettingsScreen: View {
    @State private var fileSizeLimitKBText: String = ""
    @State private var chunkSizeKBText: String = ""
    @State private var editorSavedMessage: String?
    @State private var terminalFontPercent: Int = TerminalFontSettings.defaultPercent
    @State private var allowExternalResources: Bool = PreviewSettingsStore.loadAllowExternalResources()

    var body: some View {
        NavigationStack {
            Form {
                Section("外觀") {
                    Text("主題與字型設定稍後加入")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section {
                    HStack {
                        Text("Terminal 字體大小")
                        Spacer()
                        Button {
                            terminalFontPercent = TerminalFontSettings.decrease(terminalFontPercent)
                            TerminalFontSettings.savePercent(terminalFontPercent)
                        } label: {
                            Image(systemName: "minus.circle.fill")
                        }
                        .disabled(terminalFontPercent <= TerminalFontSettings.minPercent)
                        Text("\(terminalFontPercent)%")
                            .monospacedDigit()
                            .frame(minWidth: 44, alignment: .center)
                        Button {
                            terminalFontPercent = TerminalFontSettings.increase(terminalFontPercent)
                            TerminalFontSettings.savePercent(terminalFontPercent)
                        } label: {
                            Image(systemName: "plus.circle.fill")
                        }
                        .disabled(terminalFontPercent >= TerminalFontSettings.maxPercent)
                    }
                    Text("編輯器字體大小稍後加入")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("視窗")
                } footer: {
                    Text("100% = 基礎字級（Menlo 14pt），範圍 \(TerminalFontSettings.minPercent)%–\(TerminalFontSettings.maxPercent)%。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("鍵盤") {
                    Text("按鍵震動開 / 關稍後加入")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section {
                    TextField("檔案大小上限（KB）", text: $fileSizeLimitKBText)
                        .keyboardType(.numberPad)
                    TextField("分段編輯一段大小（KB）", text: $chunkSizeKBText)
                        .keyboardType(.numberPad)
                    Button("儲存檔案大小設定") {
                        saveEditorSettings()
                    }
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
                    Text("超過上限的檔案會先警告、預設以唯讀預覽打開；可選擇分段編輯模式。預設上限 1 MB（1024 KB），一段 256 KB。預覽外部資源預設關閉，HTML/Markdown 預覽會阻擋外部 CSS、圖片、JS 等資源；打開後全部允許，但沙箱隔離維持，網頁 JS 仍無法存取 App 資料。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("連線與帳號") {
                    Text("GitHub 登入與已配對電腦管理稍後加入")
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
            .onAppear {
                let s = EditorSettingsStore.load()
                fileSizeLimitKBText = String(s.fileSizeLimitKB)
                chunkSizeKBText = String(s.chunkSizeKB)
                terminalFontPercent = TerminalFontSettings.loadPercent()
                allowExternalResources = PreviewSettingsStore.loadAllowExternalResources()
            }
        }
    }

    /// Parse and persist the file size limit / chunk size fields.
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
