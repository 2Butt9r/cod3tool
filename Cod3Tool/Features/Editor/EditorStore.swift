// EditorStore.swift
// Holds the EditorTab models for one connected session (todo: 編輯器內容綁定).
// One EditorTab per open editor tab, keyed by OpenFileTab.id. Loading fetches
// the remote file through SFTPClientProtocol; saving goes through
// SaveCoordinator (conflict check + write + baseline refresh).

import Foundation
import Combine
import Cod3ToolCore
import Cod3ToolSSH

@MainActor
final class EditorStore: ObservableObject {
    private let sftp: SFTPClientProtocol
    /// Loaded editor tabs, keyed by OpenFileTab.id.
    @Published private(set) var editors: [String: EditorTab] = [:]
    /// Per-tab load failure messages (e.g. file too large), keyed by tab id.
    @Published private(set) var loadErrors: [String: String] = [:]

    init(sftp: SFTPClientProtocol) {
        self.sftp = sftp
    }

    /// Get (creating on first use) the EditorTab for an open editor tab and
    /// kick off its remote load. Returns immediately with the (possibly empty)
    /// tab; content arrives via `editors`/`loadErrors` publication.
    func editor(for tab: OpenFileTab) -> EditorTab {
        if let existing = editors[tab.id] { return existing }
        let editor = EditorTab(path: tab.path)
        editors[tab.id] = editor
        Task { await load(tabID: tab.id, path: tab.path) }
        return editor
    }

    private func load(tabID: String, path: String) async {
        do {
            let attrs = try await sftp.stat(path)
            let size = attrs.size ?? 0
            if Int64(size) > EditorSettingsStore.load().fileSizeLimitBytes {
                loadErrors[tabID] = "檔案超過大小上限，請用預覽模式開啟"
                return
            }
            let data = size == 0 ? Data() : try await sftp.read(path, offset: 0, length: Int(size))
            let text = try FileTextCodec.decode(data)
            editors[tabID]?.applyLoaded(
                content: text,
                remoteMTime: attrs.mtime.map { Date(timeIntervalSince1970: TimeInterval($0)) },
                remoteSize: Int64(size)
            )
        } catch {
            loadErrors[tabID] = "載入失敗：\(error)"
        }
    }

    /// Save the tab's content to the remote file. Throws SaveError.conflict
    /// when the remote changed since the tab last loaded/saved and no
    /// resolution was given.
    func save(tabID: String, resolution: SaveResolution? = nil) async throws {
        guard let editor = editors[tabID] else { return }
        _ = try await SaveCoordinator(sftp: sftp).save(tab: editor, resolution: resolution)
    }

    /// Drop the tab's editor state (called when the tab closes).
    func discard(tabID: String) {
        editors[tabID] = nil
        loadErrors[tabID] = nil
    }
}

// EditorTabContent.swift
// Editor tab body: loads remote content via EditorStore, shows the CodeEditorView
// while editing, and handles save / conflict prompts (todo: 編輯器內容綁定,
// 關閉分頁未儲存確認). The toolbar save button lives here so the conflict
// dialog can offer 覆寫 / 另存新檔 next to the save action.

import SwiftUI
import UIKit

struct EditorTabContent: View {
    @ObservedObject var store: EditorStore
    let tab: OpenFileTab
    @ObservedObject var model: SessionMainWindowModel

    @State private var cursorPosition: Int = 0
    @State private var textView: UITextView?
    @State private var conflictMessage: String?
    @State private var errorMessage: String?
    @State private var showSaveAsPrompt = false
    @State private var saveAsName = ""
    @State private var saving = false

    var body: some View {
        let editor = store.editor(for: tab)
        return Group {
            if let loadError = store.loadErrors[tab.id] {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle)
                        .foregroundStyle(.orange)
                    Text(loadError)
                        .font(.subheadline)
                        .multilineTextAlignment(.center)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding()
            } else {
                CodeEditorView(
                    text: Binding(
                        get: { editor.content },
                        set: { newValue in
                            editor.content = newValue
                            if !editor.isDirty {
                                editor.markDirty()
                                model.setDirty(tab.id, isDirty: true)
                            }
                        }
                    ),
                    cursorPosition: $cursorPosition,
                    textView: $textView,
                    filePath: tab.path
                )
            }
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    save()
                } label: {
                    if editor.isDirty {
                        Label("儲存", systemImage: "square.and.arrow.down.fill")
                    } else {
                        Image(systemName: "square.and.arrow.down")
                    }
                }
                .disabled(saving)
                .accessibilityLabel("儲存")
            }
        }
        .alert(
            "儲存失敗",
            isPresented: Binding(
                get: { conflictMessage != nil },
                set: { if !$0 { conflictMessage = nil } }
            )
        ) {
            Button("覆寫遠端檔案") { resolveSave(resolution: .overwrite) }
            Button("另存新檔") { promptSaveAs() }
            Button("取消", role: .cancel) {}
        } message: {
            Text(conflictMessage ?? "")
        }
        .alert(
            "另存新檔",
            isPresented: $showSaveAsPrompt
        ) {
            TextField("新檔案名稱", text: $saveAsName)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("儲存", role: .none) { resolveSave(resolution: .saveAsNew(name: saveAsName)) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("輸入新檔案名稱（不可與原檔名相同）")
        }
        .alert(
            "錯誤",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func promptSaveAs() {
        conflictMessage = nil
        saveAsName = "\(tab.name) 副本"
        showSaveAsPrompt = true
    }

    private func save() {
        saving = true
        Task { @MainActor in
            do {
                try await store.save(tabID: tab.id)
                model.setDirty(tab.id, isDirty: false)
            } catch let error as SaveError where error == .conflict {
                conflictMessage = "遠端檔案在載入後被改過。要覆寫遠端版本，還是另存新檔？"
            } catch {
                errorMessage = "\(error)"
            }
            saving = false
        }
    }

    private func resolveSave(resolution: SaveResolution?) {
        conflictMessage = nil
        Task { @MainActor in
            do {
                try await store.save(tabID: tab.id, resolution: resolution)
                model.setDirty(tab.id, isDirty: false)
            } catch {
                errorMessage = "\(error)"
            }
        }
    }
}