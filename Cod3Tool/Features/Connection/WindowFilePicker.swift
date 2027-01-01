// WindowFilePicker.swift
// In-window simplified file explorer (todo: 視窗內檔案總管). Shown inside a
// window when the user taps "+": drill in folder by folder (Windows-folder
// style) starting from the workspace root, used only to pick a file to open
// as a tab. No add / rename / delete. Top row: Terminal / Git shortcuts and
// "上一頁" (one level up; at the chosen root it exits the picker and returns
// to the original tab — never above the root).

import SwiftUI
import Cod3ToolSSH

@MainActor
final class WindowFilePickerModel: ObservableObject {
    @Published private(set) var currentPath: String
    @Published private(set) var folders: [RemoteFile] = []
    @Published private(set) var files: [RemoteFile] = []
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?

    let root: String
    private let engine: SFTEngine

    init(engine: SFTEngine, root: String) {
        self.engine = engine
        self.root = root
        self.currentPath = root
    }

    var isAtRoot: Bool { currentPath == root }

    /// List the current directory: folders first, files after, each group
    /// sorted by name (todo: 排序 — 固定資料夾在前、檔案在後).
    func loadCurrent() {
        load(path: currentPath)
    }

    func enter(_ folder: RemoteFile) {
        currentPath = folder.path
        loadCurrent()
    }

    /// Go up one folder. Returns false when already at the workspace root —
    /// the caller exits the picker (cannot go above the root).
    @discardableResult
    func goUp() -> Bool {
        guard !isAtRoot, let parent = Self.parent(of: currentPath) else { return false }
        currentPath = parent
        loadCurrent()
        return true
    }

    /// Parent of a remote path ("/a/b" -> "/a", "/a" -> "/", "/" -> nil).
    static func parent(of path: String) -> String? {
        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
        guard let slash = trimmed.lastIndex(of: "/") else { return nil }
        let parent = String(trimmed[..<slash])
        return parent.isEmpty ? "/" : parent
    }

    private func load(path: String) {
        isLoading = true
        errorMessage = nil
        Task {
            do {
                let entries = try await engine.listDirectory(path: path)
                let all = entries.map { RemoteFile(entry: $0, parentPath: path) }
                let sorted = all.sorted {
                    $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                }
                self.folders = sorted.filter { $0.isDirectory }
                self.files = sorted.filter { !$0.isDirectory }
                self.isLoading = false
            } catch {
                self.folders = []
                self.files = []
                self.isLoading = false
                self.errorMessage = Self.chineseError(error)
            }
        }
    }

    static func chineseError(_ error: Error) -> String {
        if let sftp = error as? SFTPClient.SFTPClientError {
            return sftp.description
        }
        return "讀取資料夾失敗：\(error.localizedDescription)"
    }
}

/// The simplified in-window explorer (todo: 視窗內檔案總管).
struct WindowFilePicker: View {
    @ObservedObject var model: WindowFilePickerModel
    var onOpenTerminal: () -> Void
    var onOpenGit: () -> Void
    var onOpenBrowser: () -> Void = {}
    var onSelectFile: (RemoteFile) -> Void
    var onExit: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            topRow
            Divider()
            pathBar
            list
        }
    }

    /// Top row: Terminal / Git shortcuts + "上一頁".
    private var topRow: some View {
        HStack(spacing: 8) {
            Button("Terminal", action: onOpenTerminal)
                .buttonStyle(.bordered)
            Button("Git", action: onOpenGit)
                .buttonStyle(.bordered)
            Button("瀏覽器", action: onOpenBrowser)
                .buttonStyle(.bordered)
            Spacer()
            Button {
                if !model.goUp() { onExit() }
            } label: {
                Label("上一頁", systemImage: "chevron.up")
            }
            .buttonStyle(.bordered)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    /// Current path, shown above the list.
    private var pathBar: some View {
        Text(model.currentPath)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
    }

    private var list: some View {
        Group {
            if model.isLoading {
                VStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else if let message = model.errorMessage {
                VStack(spacing: 12) {
                    Spacer()
                    Text(message)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("重新整理") { model.loadCurrent() }
                        .buttonStyle(.borderedProminent)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding()
            } else if model.folders.isEmpty && model.files.isEmpty {
                VStack {
                    Spacer()
                    Text("空的資料夾")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                List {
                    ForEach(model.folders) { folder in
                        row(folder, isFolder: true) { model.enter(folder) }
                    }
                    ForEach(model.files) { file in
                        row(file, isFolder: false) { onSelectFile(file) }
                    }
                }
                .listStyle(.plain)
            }
        }
    }

    private func row(_ item: RemoteFile, isFolder: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: isFolder ? "folder" : FileIcons.symbol(for: item))
                    .foregroundStyle(isFolder ? Color.blue : FileIcons.color(for: item))
                    .frame(width: 22)
                Text(item.name)
                    .lineLimit(1)
                Spacer()
                if isFolder {
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isFolder ? "資料夾 \(item.name)" : item.name)
    }
}

