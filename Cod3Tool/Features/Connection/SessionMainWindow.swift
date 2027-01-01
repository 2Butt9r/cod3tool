// SessionMainWindow.swift
// Minimal main window for a connected session (todo: 檔案樹 UI — the surface
// the file-tree drawer opens files into, per rules.md §4.3). Holds opened
// files as tabs (editor or preview) with a welcome page when empty. The full
// tab system (drag reorder, unsaved check, landscape two-window, detailed
// welcome) is a later todo item; this is the minimal anchor the drawer needs.

import SwiftUI

/// A tab opened in the main window. File tabs use `id` = mode + path, so the
/// same file opened the same way is not duplicated (rules.md §4.3).
/// Terminal / Git tabs get unique ids (each Terminal tab is its own session).
struct OpenFileTab: Identifiable, Equatable {
    enum Mode: Equatable { case editor, preview, terminal, git }
    let id: String
    let path: String
    let name: String
    let mode: Mode
    /// True while the tab has unsaved changes (shown as a dot on the chip).
    /// Set by the editor / save flow (todo: 儲存流程); the tab bar only reads it.
    var isDirty: Bool = false

    init(path: String, name: String, mode: Mode) {
        self.init(id: "\(Self.prefix(for: mode)):\(path)", path: path, name: name, mode: mode)
    }

    init(id: String, path: String, name: String, mode: Mode) {
        self.id = id
        self.path = path
        self.name = name
        self.mode = mode
    }

    private static func prefix(for mode: Mode) -> String {
        switch mode {
        case .editor: return "e"
        case .preview: return "p"
        case .terminal: return "t"
        case .git: return "g"
        }
    }
}

@MainActor
final class SessionMainWindowModel: ObservableObject {
    @Published private(set) var tabs: [OpenFileTab] = []
    @Published var activeID: String?
    /// SSH connection backing Terminal tabs (set by SessionScreen before use).
    var sshService: SSHSessionService?
    /// One shell session per Terminal tab, keyed by tab id.
    private var terminalSessions: [String: RelayShellSession] = [:]
    /// Lookup for the tab content view (TerminalView needs the session).
    func terminalSession(for tabID: String) -> RelayShellSession? {
        terminalSessions[tabID]
    }
    /// One Git view model per Git tab (Phase 7), keyed by tab id so
    /// selection/message state survives tab switches.
    private var gitViewModels: [String: GitViewModel] = [:]
    func gitViewModel(for tabID: String) -> GitViewModel? {
        if let existing = gitViewModels[tabID] { return existing }
        guard let sshService else { return nil }
        let model = GitViewModel(service: GitService(service: sshService))
        gitViewModels[tabID] = model
        return model
    }
    /// True while the in-window file picker (todo: 視窗內檔案總管) is showing
    /// in place of the tab content. Opening it does not change `activeID`,
    /// so exiting returns to the original tab.
    @Published var pickerOpen = false
    /// Save hook for closing dirty tabs (todo: 關閉分頁未儲存確認). When set,
    /// the close confirmation's 儲存 button calls it; the tab closes only if
    /// the save succeeds. When nil the 儲存 button is disabled.
    var saveHandler: ((OpenFileTab) async throws -> Void)?
    /// Called when a tab is closed so the EditorStore can drop its state.
    var onCloseTab: ((String) -> Void)?

    var activeTab: OpenFileTab? {
        guard let id = activeID else { return nil }
        return tabs.first { $0.id == id }
    }

    func open(path: String, name: String, mode: OpenFileTab.Mode) {
        let tab = OpenFileTab(path: path, name: name, mode: mode)
        if let idx = tabs.firstIndex(where: { $0.id == tab.id }) {
            tabs[idx] = tab
        } else {
            tabs.append(tab)
        }
        activeID = tab.id
    }

    /// Terminal / Git shortcuts from the in-window picker's top row. Each
    /// Terminal tab is its own session (todo: Terminal 一個分頁就是一個
    /// session), so ids are unique. Tab content is a placeholder until the
    /// Terminal / Git tab items land.
    func openTerminal() {
        let tab = OpenFileTab(id: "t:\(UUID().uuidString)", path: "", name: "Terminal", mode: .terminal)
        tabs.append(tab)
        activeID = tab.id
        // One shell channel per Terminal tab (todo: Terminal 一個分頁就是一個 session).
        if let sshService {
            let session = RelayShellSession(service: sshService)
            terminalSessions[tab.id] = session
            Task { try? await session.start() }
        }
    }

    func openGit() {
        let tab = OpenFileTab(id: "g:\(UUID().uuidString)", path: "", name: "Git", mode: .git)
        tabs.append(tab)
        activeID = tab.id
    }

    func close(_ id: String) {
        gitViewModels.removeValue(forKey: id)
        if let session = terminalSessions.removeValue(forKey: id) {
            Task { await session.disconnect() }
        }
        tabs.removeAll { $0.id == id }
        onCloseTab?(id)
        if activeID == id {
            activeID = tabs.last?.id
        }
    }

    // MARK: - Tab bar drag support (todo: 分頁列 UI)

    init() {
        TabDragCoordinator.shared.register(self)
    }

    // No deinit needed: TabDragCoordinator holds weak references, so a
    // deallocated window model simply becomes nil in the registry and is
    // filtered out lazily. (A @MainActor class's deinit is nonisolated, so
    // calling back into the actor-isolated singleton from it is unsafe.)

    func hasTab(_ id: String) -> Bool {
        tabs.contains { $0.id == id }
    }

    /// Mark the tab with `id` dirty / clean (dirty dot on the chip).
    func setDirty(_ id: String, isDirty: Bool) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs[idx].isDirty = isDirty
    }

    /// Remove the tab with `id` and return it (used when moving a tab to
    /// another window's tab bar in landscape).
    func take(tabID: String) -> OpenFileTab? {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return nil }
        let tab = tabs.remove(at: idx)
        if activeID == tabID {
            activeID = tabs.indices.contains(min(idx, tabs.count - 1))
                ? tabs[min(idx, tabs.count - 1)].id
                : tabs.last?.id
        }
        return tab
    }

    /// Reorder: move the tab `tabID` to just before the tab `targetID`
    /// (nil = move to the end). Same-window drag only.
    func move(tabID: String, before targetID: String?) {
        guard let from = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        let tab = tabs.remove(at: from)
        let to: Int
        if let targetID, let targetIdx = tabs.firstIndex(where: { $0.id == targetID }) {
            to = targetIdx
        } else {
            to = tabs.count
        }
        tabs.insert(tab, at: to)
    }

    /// Insert a tab taken from another window (cross-window move in
    /// landscape). Skips duplicates: if this window already has a tab with
    /// the same id, the incoming copy is dropped.
    func insert(_ tab: OpenFileTab, before targetID: String?) {
        guard !hasTab(tab.id) else { return }
        let to: Int
        if let targetID, let targetIdx = tabs.firstIndex(where: { $0.id == targetID }) {
            to = targetIdx
        } else {
            to = tabs.count
        }
        tabs.insert(tab, at: to)
        activeID = tab.id
    }
}

struct SessionMainWindow: View {
    @ObservedObject var model: SessionMainWindowModel
    @ObservedObject var editorStore: EditorStore
    @ObservedObject var previewStore: PreviewStore
    let filePicker: WindowFilePickerModel
    let folderName: String
    var onOpenDrawer: () -> Void
    var onPickFile: (RemoteFile) -> Void
    var onOpenSearch: () -> Void
    var onDisconnect: () -> Void
    /// Tab whose close was requested while dirty (todo: 關閉分頁未儲存確認).
    @State private var pendingCloseTab: OpenFileTab?

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider()
            if model.pickerOpen {
                WindowFilePicker(
                    model: filePicker,
                    onOpenTerminal: {
                        model.openTerminal()
                        model.pickerOpen = false
                    },
                    onOpenGit: {
                        model.openGit()
                        model.pickerOpen = false
                    },
                    onSelectFile: { file in
                        model.pickerOpen = false
                        onPickFile(file)
                    },
                    onExit: { model.pickerOpen = false }
                )
            } else if let tab = model.activeTab {
                tabContent(tab)
            } else {
                welcome
            }
        }
        // 關閉分頁：有未儲存先彈確認（儲存 / 不儲存 / 取消）。
        .confirmationDialog(
            "有未儲存的變更，要儲存嗎？",
            isPresented: Binding(
                get: { pendingCloseTab != nil },
                set: { if !$0 { pendingCloseTab = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingCloseTab
        ) { tab in
            Button("儲存") {
                pendingCloseTab = nil
                guard let handler = model.saveHandler else { return }
                Task { @MainActor in
                    do {
                        try await handler(tab)
                        model.close(tab.id)
                    } catch {
                        // 儲存失敗：分頁保持開啟，髒旗標不變。
                    }
                }
            }
            .disabled(model.saveHandler == nil)
            Button("不儲存", role: .destructive) {
                model.close(tab.id)
                pendingCloseTab = nil
            }
            Button("取消", role: .cancel) {
                pendingCloseTab = nil
            }
        } message: { _ in
            Text(pendingCloseTab?.name ?? "")
        }
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            Button(action: onOpenDrawer) {
                Image(systemName: "sidebar.leading")
            }
            .accessibilityLabel("檔案總管")
            if model.tabs.isEmpty {
                Text(folderName)
                    .font(.headline)
                    .lineLimit(1)
            } else {
                tabBar
            }
            Spacer()
            Button {
                model.pickerOpen = true
                filePicker.loadCurrent()
            } label: {
                Image(systemName: "plus")
            }
            .accessibilityLabel("開新分頁")
            Button(action: onOpenSearch) {
                Image(systemName: "magnifyingglass")
            }
            .accessibilityLabel("檔案搜尋")
            Button(action: onDisconnect) {
                Image(systemName: "xmark.circle")
            }
            .accessibilityLabel("斷開連線")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }

    private var tabBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(model.tabs) { tab in
                    tabChip(tab)
                }
                // Trailing drop zone: dropping here appends the tab at the
                // end (same window reorder, or cross-window move in
                // landscape).
                Color.clear
                    .frame(width: 24, height: 1)
                    .dropDestination(for: String.self) { items, _ in
                        guard let tabID = items.first else { return false }
                        TabDragCoordinator.shared.handleDrop(
                            tabID: tabID,
                            targetModel: model,
                            targetID: nil
                        )
                        return true
                    }
            }
        }
    }

    private func tabChip(_ tab: OpenFileTab) -> some View {
        HStack(spacing: 4) {
            Image(systemName: tabIcon(tab.mode))
                .font(.caption)
            Text(tab.name)
                .font(.footnote)
                .lineLimit(1)
            if tab.isDirty {
                // 髒檔圓點：未儲存變更提示（todo: 分頁列 UI）。
                Circle()
                    .fill(Color.orange)
                    .frame(width: 6, height: 6)
                    .accessibilityLabel("未儲存")
            }
            Button {
                // 有未儲存先彈確認（儲存 / 不儲存 / 取消）；乾淨分頁直接關。
                if tab.isDirty {
                    pendingCloseTab = tab
                } else {
                    model.close(tab.id)
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            model.activeID == tab.id ? Color.accentColor.opacity(0.18) : Color.clear,
            in: Capsule()
        )
        .contentShape(Capsule())
        .onTapGesture { model.activeID = tab.id }
        // 分頁可拖動調整順序；橫式拖到另一個視窗的分頁列上移過去
        // （todo: 分頁列 UI）。Drop on this chip = insert before it.
        .draggable(tab.id) {
            tabChipPreview(tab)
        }
        .dropDestination(for: String.self) { items, _ in
            guard let tabID = items.first, tabID != tab.id else { return false }
            TabDragCoordinator.shared.handleDrop(
                tabID: tabID,
                targetModel: model,
                targetID: tab.id
            )
            return true
        }
    }

    /// Compact drag preview shown while dragging a tab chip.
    private func tabChipPreview(_ tab: OpenFileTab) -> some View {
        HStack(spacing: 4) {
            Image(systemName: tabIcon(tab.mode))
            Text(tab.name)
                .lineLimit(1)
        }
        .font(.footnote)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(.thinMaterial, in: Capsule())
    }

    private func tabIcon(_ mode: OpenFileTab.Mode) -> String {
        switch mode {
        case .editor: return "pencil"
        case .preview: return "eye"
        case .terminal: return "terminal"
        case .git: return "arrow.triangle.branch"
        }
    }

    private func tabContent(_ tab: OpenFileTab) -> some View {
        Group {
            switch tab.mode {
            case .terminal:
                if let session = model.terminalSession(for: tab.id) {
                    TerminalView(session: session)
                } else {
                    placeholder(icon: "terminal", title: "Terminal", note: "Terminal 分頁（待實作）")
                }
            case .git:
                if let gitModel = model.gitViewModel(for: tab.id) {
                    GitTabContent(model: gitModel)
                } else {
                    placeholder(icon: "arrow.triangle.branch", title: "Git", note: "連線尚未就緒，無法使用 Git")
                }
            default:
                fileContent(tab)
            }
        }
    }

    private func fileContent(_ tab: OpenFileTab) -> some View {
        Group {
        if tab.mode == .editor {
            EditorTabContent(store: editorStore, tab: tab, model: model)
        } else {
            // 預覽分頁（Phase 6）：Markdown/HTML/圖片/唯讀文字。
            PreviewTabContent(store: previewStore, tab: tab)
        }
        }
    }

    private func placeholder(icon: String, title: String, note: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text(title)
                .font(.headline)
            Text(note)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    private var welcome: some View {
        VStack(spacing: 12) {
            Image(systemName: "folder")
                .font(.system(size: 44))
                .foregroundStyle(.blue)
            Text(folderName)
                .font(.title2.bold())
            Text("從左側抽屜選檔案開啟，或點上方 + 開新分頁")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }
}
