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
    /// True while the in-window file picker (todo: 視窗內檔案總管) is showing
    /// in place of the tab content. Opening it does not change `activeID`,
    /// so exiting returns to the original tab.
    @Published var pickerOpen = false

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
    }

    func openGit() {
        let tab = OpenFileTab(id: "g:\(UUID().uuidString)", path: "", name: "Git", mode: .git)
        tabs.append(tab)
        activeID = tab.id
    }

    func close(_ id: String) {
        tabs.removeAll { $0.id == id }
        if activeID == id {
            activeID = tabs.last?.id
        }
    }
}

struct SessionMainWindow: View {
    @ObservedObject var model: SessionMainWindowModel
    let filePicker: WindowFilePickerModel
    let folderName: String
    var onOpenDrawer: () -> Void
    var onPickFile: (RemoteFile) -> Void
    var onOpenSearch: () -> Void
    var onDisconnect: () -> Void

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
            Button {
                model.close(tab.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            model.activeID == tab.id ? Color.accentColor.opacity(0.18) : Color.clear,
            in: Capsule()
        )
        .onTapGesture { model.activeID = tab.id }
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
                placeholder(icon: "terminal", title: "Terminal", note: "Terminal 分頁（待實作）")
            case .git:
                placeholder(icon: "arrow.triangle.branch", title: "Git", note: "Git 分頁（待實作）")
            default:
                fileContent(tab)
            }
        }
    }

    private func fileContent(_ tab: OpenFileTab) -> some View {
        VStack(spacing: 10) {
            Image(systemName: tabIcon(tab.mode))
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text(tab.mode == .editor ? "編輯器" : "預覽")
                .font(.headline)
            Text(tab.name)
                .font(.subheadline)
            Text(tab.path)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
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
