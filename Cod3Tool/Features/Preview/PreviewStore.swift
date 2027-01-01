// PreviewStore.swift
// Holds preview tab state for one connected session (todo: Phase 6 預覽器).
// One PreviewTabState per open preview tab, keyed by OpenFileTab.id.
// Content loads through SFTPClientProtocol; when the same file is also open
// in an editor tab, the preview follows the editor's live content after a
// 300 ms pause (todo: Markdown 預覽輸入暫停 300 ms 或儲存後更新).

import Foundation
import Combine
import Cod3ToolCore
import Cod3ToolSSH

/// What a preview tab renders, decided by file extension.
enum PreviewKind: Equatable {
    case markdown
    case html
    case image
    /// Any other file (e.g. over-limit read-only preview): plain text.
    case text

    static func classify(path: String) -> PreviewKind {
        let ext = (path as NSString).pathExtension.lowercased()
        if FileOpenKind.imageExtensions.contains(ext) { return .image }
        switch ext {
        case "md", "markdown": return .markdown
        case "html", "htm": return .html
        default: return .text
        }
    }
}

/// Loaded state of one preview tab.
struct PreviewTabState: Equatable {
    var kind: PreviewKind
    /// Text content for markdown/html/text previews.
    var text: String = ""
    /// Raw bytes for image previews.
    var imageData: Data?
    var isLoading: Bool = true
    /// Chinese, human-readable load failure (todo: 預覽錯誤).
    var errorMessage: String?
}

@MainActor
final class PreviewStore: ObservableObject {
    /// Hard cap so a huge file cannot OOM the preview (over-limit files are
    /// warned about before opening; this is the last line of defense).
    static let maxPreviewBytes: Int64 = 16 * 1024 * 1024

    private let sftp: SFTPClientProtocol
    /// Editor tabs of the same session, for live 300 ms updates. Weak: the
    /// session view model owns both stores.
    weak var editorStore: EditorStore?
    @Published private(set) var states: [String: PreviewTabState] = [:]
    private var debounceTasks: [String: Task<Void, Never>] = [:]
    private var editorCancellable: AnyCancellable?

    init(sftp: SFTPClientProtocol) {
        self.sftp = sftp
    }

    /// The SFTP client, shared with the preview scheme handler so relative
    /// resources (CSS/JS/images next to the previewed file) load from the
    /// computer side.
    var fileClient: SFTPClientProtocol { sftp }

    /// Start following editor changes (call once after editorStore is set).
    func bindEditorUpdates() {
        guard editorCancellable == nil, let editorStore else { return }
        editorCancellable = editorStore.objectWillChange
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.scheduleLiveRefresh()
                }
            }
    }

    /// Get (creating + loading on first use) the state for a preview tab.
    func state(for tab: OpenFileTab) -> PreviewTabState {
        if let existing = states[tab.id] { return existing }
        let state = PreviewTabState(kind: PreviewKind.classify(path: tab.path))
        states[tab.id] = state
        Task { await load(tabID: tab.id, path: tab.path) }
        return state
    }

    /// Re-read the file from the computer side (manual refresh / after save).
    func reload(tab: OpenFileTab) {
        states[tab.id]?.isLoading = true
        states[tab.id]?.errorMessage = nil
        Task { await load(tabID: tab.id, path: tab.path) }
    }

    /// Drop the tab's preview state (called when the tab closes).
    func discard(tabID: String) {
        states[tabID] = nil
        debounceTasks[tabID]?.cancel()
        debounceTasks[tabID] = nil
    }

    private func load(tabID: String, path: String) async {
        // Live editor content wins over the remote copy when the same file
        // is open for editing (unsaved changes preview immediately).
        if let live = liveEditorText(forPath: path) {
            states[tabID]?.text = live
            states[tabID]?.isLoading = false
            states[tabID]?.errorMessage = nil
            return
        }
        do {
            let attrs = try await sftp.stat(path)
            let size = Int64(attrs.size ?? 0)
            if size > Self.maxPreviewBytes {
                states[tabID]?.isLoading = false
                states[tabID]?.errorMessage = "檔案太大（\(size / 1024 / 1024) MB），預覽上限 \(Self.maxPreviewBytes / 1024 / 1024) MB，無法預覽。"
                return
            }
            let data = size == 0 ? Data() : try await sftp.read(path, offset: 0, length: Int(size))
            guard states[tabID] != nil else { return }
            if states[tabID]?.kind == .image {
                states[tabID]?.imageData = data
            } else {
                states[tabID]?.text = try FileTextCodec.decode(data)
            }
            states[tabID]?.isLoading = false
            states[tabID]?.errorMessage = nil
        } catch {
            guard states[tabID] != nil else { return }
            states[tabID]?.isLoading = false
            states[tabID]?.errorMessage = "預覽載入失敗：\(error)。請確認電腦端還連著，再點重新整理。"
        }
    }

    /// Current editor content for `path` if that file is open in an editor
    /// tab of this session (editor tab ids are "e:" + path).
    private func liveEditorText(forPath path: String) -> String? {
        editorStore?.editors["e:\(path)"]?.content
    }

    /// Editor content changed somewhere: after a 300 ms pause, refresh any
    /// preview tab whose file is open in the editor and whose text differs.
    private func scheduleLiveRefresh() {
        for (tabID, state) in states where state.kind == .markdown || state.kind == .html {
            let path = String(tabID.dropFirst(2)) // strip "p:"
            guard let live = liveEditorText(forPath: path), live != state.text else { continue }
            debounceTasks[tabID]?.cancel()
            debounceTasks[tabID] = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard !Task.isCancelled, let self else { return }
                if let current = self.liveEditorText(forPath: path) {
                    self.states[tabID]?.text = current
                    self.states[tabID]?.isLoading = false
                    self.states[tabID]?.errorMessage = nil
                }
            }
        }
    }
}
