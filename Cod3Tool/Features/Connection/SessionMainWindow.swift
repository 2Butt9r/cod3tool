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
    enum Mode: Equatable { case editor, preview, terminal, git, browser }
    let id: String
    let path: String
    let name: String
    let mode: Mode
    /// True while the tab has unsaved changes (shown as a dot on the chip).
    /// Set by the editor / save flow (todo: 儲存流程); the tab bar only reads it.
    var isDirty: Bool = false
    /// Which window this tab belongs to (1 = main, 2 = secondary).
    /// Portrait merges both windows into one tab bar marked ①/②;
    /// rotating back to landscape splits by this value (Phase 8).
    var originWindow: Int = 1

    init(path: String, name: String, mode: Mode, originWindow: Int = 1) {
        self.init(id: "\(Self.prefix(for: mode)):\(path)", path: path, name: name, mode: mode, originWindow: originWindow)
    }

    init(id: String, path: String, name: String, mode: Mode, originWindow: Int = 1) {
        self.id = id
        self.path = path
        self.name = name
        self.mode = mode
        self.originWindow = originWindow
    }

    private static func prefix(for mode: Mode) -> String {
        switch mode {
        case .editor: return "e"
        case .preview: return "p"
        case .terminal: return "t"
        case .git: return "g"
        case .browser: return "b"
        }
    }
}

@MainActor
final class SessionMainWindowModel: ObservableObject {
    @Published private(set) var tabs: [OpenFileTab] = []
    /// Active tab per window (1 = main, 2 = secondary). One model holds
    /// every tab; each window view filters by `originWindow`, so rotation
    /// never recreates tabs, sessions, or scroll state (Phase 8).
    @Published var activeIDs: [Int: String] = [:]
    /// Whether the secondary window is shown in landscape.
    @Published var showSecondWindow = false
    /// Last window whose tab was activated (portrait merged view follows it).
    @Published var lastActivatedWindow = 1
    var activeID: String? {
        get { activeIDs[1] }
        set { activeIDs[1] = newValue }
    }
    func tabs(in window: Int) -> [OpenFileTab] { tabs.filter { $0.originWindow == window } }
    func activeTab(in window: Int) -> OpenFileTab? {
        guard let id = activeIDs[window] else { return nil }
        return tabs.first { $0.id == id && $0.originWindow == window }
    }
    func setActive(_ id: String?, in window: Int) { activeIDs[window] = id; lastActivatedWindow = window }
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
    @Published var pickerOpenWindows: Set<Int> = []
    var pickerOpen: Bool {
        get { pickerOpenWindows.contains(1) }
        set { setPickerOpen(newValue, in: 1) }
    }
    func isPickerOpen(in window: Int) -> Bool { pickerOpenWindows.contains(window) }
    func setPickerOpen(_ open: Bool, in window: Int) {
        if open { pickerOpenWindows.insert(window) } else { pickerOpenWindows.remove(window) }
    }
    /// Save hook for closing dirty tabs (todo: 關閉分頁未儲存確認). When set,
    /// the close confirmation's 儲存 button calls it; the tab closes only if
    /// the save succeeds. When nil the 儲存 button is disabled.
    var saveHandler: ((OpenFileTab) async throws -> Void)?
    /// Called when a tab is closed so the EditorStore can drop its state.
    var onCloseTab: ((String) -> Void)?

    var activeTab: OpenFileTab? { activeTab(in: 1) }

    func open(path: String, name: String, mode: OpenFileTab.Mode, in window: Int = 1) {
        let tab = OpenFileTab(path: path, name: name, mode: mode, originWindow: window)
        // Same file + same mode in the SAME window: no duplicate.
        if let idx = tabs.firstIndex(where: { $0.id == tab.id && $0.originWindow == window }) {
            tabs[idx].isDirty = tabs[idx].isDirty
        } else if tabs.contains(where: { $0.id == tab.id }) {
            // Same file+mode already open in the other window: ids must stay
            // unique for editor/preview stores, so suffix the window.
            var copy = tab
            copy = OpenFileTab(id: tab.id + "#w\(window)", path: path, name: name, mode: mode, originWindow: window)
            tabs.append(copy)
            activeIDs[window] = copy.id
            lastActivatedWindow = window
            return
        } else {
            tabs.append(tab)
        }
        activeIDs[window] = tab.id
        lastActivatedWindow = window
    }

    /// Terminal / Git shortcuts from the in-window picker's top row. Each
    /// Terminal tab is its own session (todo: Terminal 一個分頁就是一個
    /// session), so ids are unique. Tab content is a placeholder until the
    /// Terminal / Git tab items land.
    func openTerminal(in window: Int = 1) {
        let tab = OpenFileTab(id: "t:\(UUID().uuidString)", path: "", name: "Terminal", mode: .terminal, originWindow: window)
        tabs.append(tab)
        activeIDs[window] = tab.id
        lastActivatedWindow = window
        // One shell channel per Terminal tab (todo: Terminal 一個分頁就是一個 session).
        if let sshService {
            let session = RelayShellSession(service: sshService)
            terminalSessions[tab.id] = session
            Task { try? await session.start() }
        }
    }

    func openGit(in window: Int = 1) {
        let tab = OpenFileTab(id: "g:\(UUID().uuidString)", path: "", name: "Git", mode: .git, originWindow: window)
        tabs.append(tab)
        activeIDs[window] = tab.id
        lastActivatedWindow = window
    }

    /// One browser model per Browser tab (Butter 2027-01-02), keyed by
    /// tab id so page/address state survives tab switches. Traffic is
    /// fetched by the paired computer (localhost works).
    private var browserModels: [String: BrowserTabModel] = [:]
    func browserModel(for tabID: String) -> BrowserTabModel? {
        if let existing = browserModels[tabID] { return existing }
        guard let sshService else { return nil }
        let model = BrowserTabModel(service: BrowserFetchService(service: sshService))
        browserModels[tabID] = model
        return model
    }

    func openBrowser(in window: Int = 1) {
        let tab = OpenFileTab(id: "b:\(UUID().uuidString)", path: "", name: "瀏覽器", mode: .browser, originWindow: window)
        tabs.append(tab)
        activeIDs[window] = tab.id
        lastActivatedWindow = window
    }

    func close(_ id: String) {
        gitViewModels.removeValue(forKey: id)
        browserModels.removeValue(forKey: id)
        if let session = terminalSessions.removeValue(forKey: id) {
            Task { await session.disconnect() }
        }
        let closedWindow = tabs.first { $0.id == id }?.originWindow ?? 1
        tabs.removeAll { $0.id == id }
        onCloseTab?(id)
        if activeIDs[closedWindow] == id {
            activeIDs[closedWindow] = tabs.last { $0.originWindow == closedWindow }?.id
        }
        // Secondary window's last tab closed: the window collapses.
        if closedWindow == 2 && tabs(in: 2).isEmpty {
            showSecondWindow = false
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
        if activeIDs[tab.originWindow] == tabID {
            activeIDs[tab.originWindow] = tabs.last { $0.originWindow == tab.originWindow }?.id
        }
        return tab
    }

    /// Reorder: move the tab `tabID` to just before the tab `targetID`
    /// (nil = move to the end). Same-window drag only.
    func move(tabID: String, before targetID: String?, toWindow: Int? = nil) {
        guard let from = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        var tab = tabs.remove(at: from)
        if let toWindow { tab.originWindow = toWindow }
        let to: Int
        if let targetID, let targetIdx = tabs.firstIndex(where: { $0.id == targetID }) {
            to = targetIdx
        } else {
            to = tabs.count
        }
        tabs.insert(tab, at: to)
        if let toWindow { activeIDs[toWindow] = tab.id }
    }

    /// Insert a tab taken from another window (cross-window move in
    /// landscape). Skips duplicates: if this window already has a tab with
    /// the same id, the incoming copy is dropped.
    func insert(_ tab: OpenFileTab, before targetID: String?, toWindow: Int = 1) {
        guard !hasTab(tab.id) else { return }
        var tab = tab
        tab.originWindow = toWindow
        let to: Int
        if let targetID, let targetIdx = tabs.firstIndex(where: { $0.id == targetID }) {
            to = targetIdx
        } else {
            to = tabs.count
        }
        tabs.insert(tab, at: to)
        activeIDs[toWindow] = tab.id
    }
}

struct SessionMainWindow: View {
    @ObservedObject var model: SessionMainWindowModel
    @ObservedObject var editorStore: EditorStore
    @ObservedObject var previewStore: PreviewStore
    let filePicker: WindowFilePickerModel
    let folderName: String
    var computerName: String = ""
    /// 1 = main window, 2 = secondary (landscape split).
    var windowIndex: Int = 1
    /// Portrait: one window, tab bar merges main then secondary tabs,
    /// each marked ①/② by origin (Phase 8).
    var mergedPortrait: Bool = false
    var onOpenDrawer: () -> Void
    var onPickFile: (RemoteFile) -> Void
    var onOpenSearch: () -> Void
    var onDisconnect: () -> Void
    var onNewFile: (() -> Void)? = nil

    private var visibleTabs: [OpenFileTab] {
        mergedPortrait ? model.tabs(in: 1) + model.tabs(in: 2) : model.tabs(in: windowIndex)
    }
    private var visibleActiveTab: OpenFileTab? {
        if mergedPortrait {
            return model.activeTab(in: model.lastActivatedWindow)
                ?? model.activeTab(in: 1) ?? model.activeTab(in: 2)
        }
        return model.activeTab(in: windowIndex)
    }
    /// Tab whose close was requested while dirty (todo: 關閉分頁未儲存確認).
    @State private var pendingCloseTab: OpenFileTab?

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider()
            if model.isPickerOpen(in: windowIndex) {
                WindowFilePicker(
                    model: filePicker,
                    onOpenTerminal: {
                        model.openTerminal(in: windowIndex)
                        model.setPickerOpen(false, in: windowIndex)
                    },
                    onOpenGit: {
                        model.openGit(in: windowIndex)
                        model.setPickerOpen(false, in: windowIndex)
                    },
                    onOpenBrowser: {
                        model.openBrowser(in: windowIndex)
                        model.setPickerOpen(false, in: windowIndex)
                    },
                    onSelectFile: { file in
                        model.setPickerOpen(false, in: windowIndex)
                        onPickFile(file)
                    },
                    onExit: { model.setPickerOpen(false, in: windowIndex) }
                )
            } else if let tab = visibleActiveTab {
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
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("檔案總管")
            if visibleTabs.isEmpty {
                Text(folderName)
                    .font(.headline)
                    .lineLimit(1)
            } else {
                tabBar
            }
            Spacer()
            Button {
                model.setPickerOpen(true, in: windowIndex)
                filePicker.loadCurrent()
            } label: {
                Image(systemName: "plus")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("開新分頁")
            if windowIndex == 1 {
            // 簡潔檢查（144）：每天用的留著（抽屜、開新分頁），
            // 搜尋與斷開收進「...」，不要機長室式一排按鈕。
            Menu {
                Button(action: onOpenSearch) {
                    Label("檔案搜尋", systemImage: "magnifyingglass")
                }
                Button(role: .destructive, action: onDisconnect) {
                    Label("斷開連線", systemImage: "xmark.circle")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("更多動作")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }

    private var tabBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(visibleTabs) { tab in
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
                            targetID: nil,
                            targetWindow: windowIndex
                        )
                        return true
                    }
            }
        }
    }

    private func tabChip(_ tab: OpenFileTab) -> some View {
        HStack(spacing: 4) {
            if mergedPortrait {
                Text(tab.originWindow == 2 ? "②" : "①")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(tab.originWindow == 2 ? "副視窗" : "主視窗")
            }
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
            .frame(minWidth: 44, minHeight: 44)
            .accessibilityLabel("關閉分頁 \(tab.name)")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            model.activeIDs[tab.originWindow] == tab.id ? Color.accentColor.opacity(0.18) : Color.clear,
            in: Capsule()
        )
        .contentShape(Capsule())
        .onTapGesture { model.setActive(tab.id, in: tab.originWindow) }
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
        case .browser: return "globe"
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
            case .browser:
                if let browserModel = model.browserModel(for: tab.id) {
                    BrowserTabContent(model: browserModel)
                } else {
                    placeholder(icon: "globe", title: "瀏覽器", note: "連線尚未就緒，無法使用瀏覽器")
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
        VStack(spacing: 14) {
            Image(systemName: "folder")
                .font(.system(size: 44))
                .foregroundStyle(.blue)
            Text(folderName)
                .font(.title2.bold())
            if !computerName.isEmpty {
                Text(computerName)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Text("開啟檔案、新增檔案，或直接開 Terminal / Git / 瀏覽器")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            VStack(spacing: 10) {
                Button {
                    model.setPickerOpen(true, in: windowIndex)
                    filePicker.loadCurrent()
                } label: {
                    Label("開啟檔案", systemImage: "folder")
                        .frame(maxWidth: 260)
                }
                .buttonStyle(.borderedProminent)
                if let onNewFile {
                    Button(action: onNewFile) {
                        Label("新增檔案", systemImage: "doc.badge.plus")
                            .frame(maxWidth: 260)
                    }
                    .buttonStyle(.bordered)
                }
                Button {
                    model.openTerminal(in: windowIndex)
                } label: {
                    Label("Terminal", systemImage: "terminal")
                        .frame(maxWidth: 260)
                }
                .buttonStyle(.bordered)
                Button {
                    model.openGit(in: windowIndex)
                } label: {
                    Label("Git", systemImage: "arrow.triangle.branch")
                        .frame(maxWidth: 260)
                }
                .buttonStyle(.bordered)
                Button {
                    model.openBrowser(in: windowIndex)
                } label: {
                    Label("瀏覽器", systemImage: "globe")
                        .frame(maxWidth: 260)
                }
                .buttonStyle(.bordered)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }
}
