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

    init(host: Host, relay: RelayClient, initialFile: RecentFile? = nil,
         onDisconnect: @escaping () -> Void) {
        self.host = host
        self.relay = relay
        self.onDisconnect = onDisconnect
        _vm = StateObject(wrappedValue: SessionViewModel(hostId: host.id, hostName: host.name,
                                                         relay: relay, initialFile: initialFile))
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
                if let tree = vm.fileTree, let main = vm.mainWindow, let picker = vm.filePicker, let store = vm.editorStore, let preview = vm.previewStore {
                    sessionReadyView(root: root, tree: tree, main: main, picker: picker, store: store, preview: preview)
                } else {
                    ProgressView()
                }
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
        .confirmationDialog(
            "以哪種方式打開「\(vm.pendingAskFile?.name ?? "")」？",
            isPresented: $vm.showAsk,
            titleVisibility: .visible
        ) {
            Button("以編輯器打開") { vm.openAsk(mode: .editor) }
            Button("以預覽打開") { vm.openAsk(mode: .preview) }
            Button("取消", role: .cancel) {}
        }
        .alert(
            "檔案超過大小上限",
            isPresented: $vm.showOverLimitAlert
        ) {
            Button("以唯讀預覽打開") { vm.openOverLimit(mode: .preview) }
            Button("分段編輯模式打開") { vm.openOverLimit(mode: .editor) }
            Button("取消", role: .cancel) { vm.pendingOverLimitFile = nil }
        } message: {
            Text("「\(vm.pendingOverLimitFile?.name ?? "")」超過你設定的檔案大小上限（預設 1 MB = 1024 KB）。超過此值可能造成卡頓，甚至閃退。唯讀預覽較安全；真的要修改時請選分段編輯模式（一段預設 256 KB）。")
        }
        .sheet(isPresented: $vm.showSettings) {
            SettingsScreen()
        }
        .alert("新增檔案", isPresented: $vm.showNewFile) {
            TextField("檔名", text: $vm.newFileName)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            Button("建立") { vm.createNewFile() }
            Button("取消", role: .cancel) {}
        } message: {
            Text(vm.newFileError ?? "在目前資料夾建立新檔案並以編輯器打開。")
        }
        .sheet(isPresented: $vm.showSearch) {
            if let search = vm.search {
                SearchResultsView(
                    model: search,
                    onOpenResult: { vm.openSearchResult($0) },
                    onClose: { vm.showSearch = false }
                )
            }
        }
    }

    // MARK: - Connected session

    private func sessionReadyView(root: String, tree: FileTreeViewModel, main: SessionMainWindowModel, picker: WindowFilePickerModel, store: EditorStore, preview: PreviewStore) -> some View {
        GeometryReader { geo in
            let drawerWidth = min(320, geo.size.width * 0.85)
            let isLandscape = geo.size.width > geo.size.height
            ZStack(alignment: .leading) {
                if isLandscape {
                    // Landscape: two windows side by side, each with its own
                    // tab bar; secondary collapses when its last tab closes
                    // and can be reopened with the split button (Phase 8).
                    HStack(spacing: 0) {
                        SessionMainWindow(
                            model: main, editorStore: store, previewStore: preview,
                            filePicker: picker,
                            folderName: Self.displayName(for: root),
                            computerName: host.name, windowIndex: 1,
                            onOpenDrawer: { vm.openDrawer() },
                            onPickFile: { vm.openFile($0, in: 1) },
                            onOpenSearch: { vm.showSearch = true },
                            onDisconnect: { vm.disconnect(); onDisconnect() },
                            onNewFile: { vm.showNewFile = true }
                        )
                        if main.showSecondWindow, let picker2 = vm.secondFilePicker {
                            Divider()
                            SessionMainWindow(
                                model: main, editorStore: store, previewStore: preview,
                                filePicker: picker2,
                                folderName: Self.displayName(for: root),
                                computerName: host.name, windowIndex: 2,
                                onOpenDrawer: { vm.openDrawer() },
                                onPickFile: { vm.openFile($0, in: 2) },
                                onOpenSearch: { vm.showSearch = true },
                                onDisconnect: { vm.disconnect(); onDisconnect() },
                                onNewFile: { vm.showNewFile = true }
                            )
                        } else {
                            VStack {
                                Button {
                                    main.showSecondWindow = true
                                } label: {
                                    Label("並排視窗", systemImage: "plus.rectangle.on.rectangle")
                                        .font(.footnote)
                                }
                                .buttonStyle(.bordered)
                                .accessibilityLabel("開啟並排視窗")
                                Spacer()
                            }
                            .padding(.top, 8)
                            .padding(.horizontal, 6)
                        }
                    }
                } else {
                    // Portrait: single window, merged tab bar with ①/②.
                    SessionMainWindow(
                        model: main, editorStore: store, previewStore: preview,
                        filePicker: picker,
                        folderName: Self.displayName(for: root),
                        computerName: host.name, windowIndex: 1,
                        mergedPortrait: true,
                        onOpenDrawer: { vm.openDrawer() },
                        onPickFile: { vm.openFile($0, in: main.lastActivatedWindow) },
                        onOpenSearch: { vm.showSearch = true },
                        onDisconnect: { vm.disconnect(); onDisconnect() },
                        onNewFile: { vm.showNewFile = true }
                    )
                }
                if vm.drawerOpen {
                    Color.black.opacity(0.4)
                        .ignoresSafeArea()
                        .onTapGesture { vm.closeDrawer() }
                        .transition(.opacity)
                    FileTreeDrawer(
                        vm: tree,
                        hostName: host.name,
                        rootName: Self.displayName(for: root),
                        onOpenFile: { vm.openFile($0) },
                        onSettings: { vm.showSettings = true }
                    )
                    .frame(width: drawerWidth)
                    .frame(maxHeight: .infinity)
                    .background(.background)
                    .ignoresSafeArea(edges: .vertical)
                    .transition(.move(edge: .leading))
                    .gesture(
                        DragGesture()
                            .onEnded { value in
                                if value.translation.width < -60 {
                                    vm.closeDrawer()
                                }
                            }
                    )
                }
            }
            .animation(.easeInOut(duration: 0.25), value: vm.drawerOpen)
        }
    }

    /// The last path component, for display ("…/Documents" -> "Documents").
    static func displayName(for path: String) -> String {
        if path == "/" { return "根目錄" }
        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
        if let slash = trimmed.lastIndex(of: "/") {
            return String(trimmed[trimmed.index(after: slash)...])
        }
        return trimmed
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
    @Published private(set) var fileTree: FileTreeViewModel?
    @Published private(set) var mainWindow: SessionMainWindowModel?
    @Published private(set) var filePicker: WindowFilePickerModel?
    @Published private(set) var secondFilePicker: WindowFilePickerModel?
    @Published var showNewFile = false
    @Published var newFileName = ""
    @Published var newFileError: String?
    private var workspaceRoot: String?
    /// 編輯器分頁 store：開檔載入、儲存、衝突偵測都走它（SaveCoordinator 由 enterWorkspace 接上）。
    @Published private(set) var editorStore: EditorStore?
    /// 預覽分頁 store（Phase 6）：Markdown/HTML/圖片預覽與 300 ms 即時更新。
    @Published private(set) var previewStore: PreviewStore?
    @Published var drawerOpen = false
    @Published var showAsk = false
    @Published var showSettings = false
    @Published var showSearch = false
    @Published private(set) var search: SearchViewModel?
    @Published private(set) var pendingAskFile: RemoteFile?
    /// 檔案大小上限警告：超過上限的檔案先警告，使用者可選唯讀預覽或分段編輯。
    @Published var pendingOverLimitFile: RemoteFile?
    @Published var showOverLimitAlert = false
    private var pendingWindow = 1

    private let hostId: String
    private let hostName: String
    private let relay: RelayClient
    private let store = WorkspaceStore()
    private var service: SSHSessionService?
    private var started = false

    /// Recent file tapped on the host list: reopen it automatically
    /// instead of stopping at the folder picker.
    private let initialFile: RecentFile?

    init(hostId: String, hostName: String, relay: RelayClient,
         initialFile: RecentFile? = nil) {
        self.hostId = hostId
        self.hostName = hostName
        self.relay = relay
        self.initialFile = initialFile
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
                                self.phase = .failed(ConnectionErrors.relayDropped(error, computerName: self.hostName))
                            }
                        }
                    }
                }
                try await service.start()
                guard let sftp = service.sftp else {
                    throw SSHSessionService.SSHSessionError.setup("SFTP 通道未開啟")
                }
                // 最近檔案點按：直接進該檔所在資料夾當工作根目錄並自動開檔，
                // 不停在選資料夾畫面。開檔走一般 openFile（.md/.html 仍會問、
                // 超過大小上限仍會警告）。
                if let initialFile {
                    let root = Self.parentPath(of: initialFile.path)
                    enterWorkspace(root: root)
                    openFile(RemoteFile(path: initialFile.path, name: initialFile.name,
                                        isDirectory: false, size: nil, mtime: nil,
                                        permissions: ""))
                    return
                }
                let startPath = store.lastRoot(hostId: hostId) ?? "/"
                let picker = FolderPickerViewModel(
                    engine: sftp,
                    store: store,
                    hostId: hostId,
                    startPath: startPath
                )
                picker.onSelect = { [weak self] path in
                    self?.enterWorkspace(root: path)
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

    static func parentPath(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/"), slash != path.startIndex else {
            return "/"
        }
        return String(path[..<slash])
    }

    /// Anchor the session on the chosen folder and open the ready screen.
    func enterWorkspace(root: String) {
        guard let service, let sftp = service.sftp else { return }
        let tree = FileTreeViewModel(engine: sftp, root: root)
        let main = SessionMainWindowModel()
        let store = EditorStore(sftp: sftp)
        let preview = PreviewStore(sftp: sftp)
        preview.editorStore = store
        preview.bindEditorUpdates()
        main.saveHandler = { [weak main] tab in
            try await store.save(tabID: tab.id)
            main?.setDirty(tab.id, isDirty: false)
        }
        main.onCloseTab = { store.discard(tabID: $0); preview.discard(tabID: $0) }
        main.sshService = service
        let picker = WindowFilePickerModel(engine: sftp, root: root)
        self.secondFilePicker = WindowFilePickerModel(engine: sftp, root: root)
        self.workspaceRoot = root
        let search = SearchViewModel(service: service)
        self.fileTree = tree
        self.mainWindow = main
        self.editorStore = store
        self.previewStore = preview
        self.filePicker = picker
        self.search = search
        self.phase = .ready(root)
        self.drawerOpen = false
        tree.loadRoot()
    }

    // MARK: Drawer

    func openDrawer() {
        drawerOpen = true
    }

    func closeDrawer() {
        drawerOpen = false
    }

    /// Open a file tapped in the drawer (rules.md §4.3): image -> preview
    /// directly, .md/.html -> ask, everything else -> editor. Closes the
    /// drawer after opening.
    func openFile(_ file: RemoteFile, in window: Int = 1) {
        pendingWindow = window
        // 檔案大小上限（todo）：超過設定上限先警告，預設唯讀預覽；
        // 使用者可選分段編輯模式。
        if Self.exceedsSizeLimit(file) {
            pendingOverLimitFile = file
            showOverLimitAlert = true
            return
        }
        switch FileOpenKind.classify(extension: file.fileExtension) {
        case .editor:
            openTab(file, mode: .editor, in: window)
            closeDrawer()
        case .preview:
            openTab(file, mode: .preview, in: window)
            closeDrawer()
        case .ask:
            pendingAskFile = file
            showAsk = true
        }
    }

    /// True when `file`'s reported size exceeds the user's configured limit
    /// (default 1 MB = 1024 KB). Unknown size (nil) never exceeds.
    static func exceedsSizeLimit(_ file: RemoteFile) -> Bool {
        guard let size = file.size else { return false }
        return Int64(size) > EditorSettingsStore.load().fileSizeLimitBytes
    }

    /// Continue an "ask" open with the mode the user chose.
    func openAsk(mode: OpenFileTab.Mode) {
        guard let file = pendingAskFile else { return }
        openTab(file, mode: mode, in: pendingWindow)
        pendingAskFile = nil
        showAsk = false
        closeDrawer()
    }

    /// Continue an over-limit open (檔案大小上限 todo): the user picked
    /// read-only preview or chunked editing after the warning alert.
    func openOverLimit(mode: OpenFileTab.Mode) {
        guard let file = pendingOverLimitFile else { return }
        openTab(file, mode: mode, in: pendingWindow)
        pendingOverLimitFile = nil
        showOverLimitAlert = false
        closeDrawer()
    }

    /// Open a search result (todo: 檔案搜尋) in the main window. The agent's
    /// search root is the SFTP jail, so "/" + relative path is the SFTP path.
    func openSearchResult(_ result: Cod3SearchResult) {
        let file = RemoteFile(
            path: result.sftpPath,
            name: result.fileName,
            isDirectory: false,
            size: nil,
            mtime: nil,
            permissions: ""
        )
        switch FileOpenKind.classify(extension: file.fileExtension) {
        case .editor:
            openTab(file, mode: .editor, in: mainWindow?.lastActivatedWindow ?? 1)
            showSearch = false
        case .preview:
            openTab(file, mode: .preview, in: mainWindow?.lastActivatedWindow ?? 1)
            showSearch = false
        case .ask:
            pendingAskFile = file
            showAsk = true
            showSearch = false
        }
    }

    private func openTab(_ file: RemoteFile, mode: OpenFileTab.Mode, in window: Int) {
        mainWindow?.open(path: file.path, name: file.name, mode: mode, in: window)
        RecentFilesStore.add(hostId: hostId, path: file.path, name: file.name)
    }

    /// 建立新檔案（歡迎頁「新增檔案」）：在工作根目錄建立並以編輯器打開。
    func createNewFile() {
        let name = newFileName.trimmingCharacters(in: .whitespaces)
        guard FileTreeViewModel.isValidNewName(name),
              let root = workspaceRoot, let sftp = service?.sftp else {
            newFileError = "檔名不合法，請換一個名稱再試。"
            showNewFile = true
            return
        }
        newFileError = nil
        newFileName = ""
        let path = root == "/" ? "/\(name)" : root + "/\(name)"
        Task {
            do {
                try await sftp.createFile(path: path)
                fileTree?.loadRoot()
                openTab(RemoteFile(path: path, name: name, isDirectory: false, size: 0, mtime: nil, permissions: ""),
                        mode: .editor, in: mainWindow?.lastActivatedWindow ?? 1)
            } catch {
                newFileError = "建立失敗，請確認連線後再試一次。"
                showNewFile = true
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

