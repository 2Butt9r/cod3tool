// FileTreeViewModel.swift
// Drives the file tree in the left drawer (todo: 檔案樹 UI).
// Lazy, snapshot-based tree: only the root and expanded folders are loaded
// over SFTP; loaded children are cached so collapse/expand is instant. Folders
// are sorted before files, each group by name (rules.md §4.3, decided
// 2026-12-13 C). The root is the user-chosen folder and cannot be navigated
// above (no parent, no drives).

import Foundation
import Combine
import Cod3ToolSSH

@MainActor
final class FileTreeViewModel: ObservableObject {
    enum RowContent {
        case node(RemoteFile)
        case loading
        case empty
        case error(String)
    }

    struct Row: Identifiable {
        let content: RowContent
        let depth: Int
        let id: String
    }

    @Published private(set) var rows: [Row] = []
    @Published private(set) var isRootLoading = false
    @Published private(set) var rootError: String?
    /// Per-directory load failures (path → Chinese prompt), shown as an inline
    /// error row with a refresh (todo: 錯誤處理 — 權限不足、目錄不存在、SFTP 斷線).
    @Published private(set) var loadErrors: [String: String] = [:]
    @Published private(set) var expandedPaths: Set<String> = []

    private let engine: SFTEngine
    private let root: String
    private var children: [String: [RemoteFile]] = [:]

    init(engine: SFTEngine, root: String) {
        self.engine = engine
        self.root = root
    }

    /// Load the root folder's contents.
    func loadRoot() {
        isRootLoading = true
        Task { await load(path: root, isRoot: true) }
    }

    /// Expand or collapse a folder. Expanding loads its children lazily.
    func toggle(_ file: RemoteFile) {
        guard file.isDirectory else { return }
        if expandedPaths.contains(file.path) {
            expandedPaths.remove(file.path)
            rebuild()
        } else {
            expandedPaths.insert(file.path)
            rebuild()
            // Re-expand of an already-loaded folder is instant: reuse the cache
            // instead of re-listing over SFTP (todo: 大目錄效能 — 100+ 不卡).
            if children[file.path] == nil {
                Task { await load(path: file.path, isRoot: false) }
            }
        }
    }

    /// Re-read the root (used by the refresh button after a failure).
    func reloadRoot() {
        children[root] = nil
        expandedPaths.removeAll()
        rows = []
        loadRoot()
    }

    /// Re-read one sub-directory after a load failure (the error row's
    /// refresh). Keeps the folder expanded and re-lists it.
    func reload(path: String) {
        children[path] = nil
        loadErrors[path] = nil
        Task { await load(path: path, isRoot: false) }
    }

    private func load(path: String, isRoot: Bool) async {
        if isRoot {
            isRootLoading = true
            rootError = nil
        } else {
            loadErrors[path] = nil
        }
        do {
            let entries = try await engine.listDirectory(path: path)
            let files = entries
                .map { RemoteFile(entry: $0, parentPath: path) }
                .sorted { Self.compare($0, $1) }
            children[path] = files
            loadErrors[path] = nil
            if isRoot {
                isRootLoading = false
            }
            rebuild()
        } catch {
            if isRoot {
                isRootLoading = false
                rootError = "讀取資料夾失敗：\(Self.chineseError(error))"
            } else {
                loadErrors[path] = Self.chineseError(error)
            }
            rebuild()
        }
    }

    /// Folders before files; each group sorted by name (case-insensitive).
    static func compare(_ a: RemoteFile, _ b: RemoteFile) -> Bool {
        if a.isDirectory != b.isDirectory { return a.isDirectory }
        return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
    }

    /// Flatten the expanded tree into ordered rows for display.
    private func rebuild() {
        var out: [Row] = []
        func walk(_ path: String, depth: Int) {
            guard let kids = children[path] else {
                if expandedPaths.contains(path) {
                    if let message = loadErrors[path] {
                        out.append(Row(content: .error(message), depth: depth + 1, id: "error:\(path)"))
                    } else {
                        out.append(Row(content: .loading, depth: depth + 1, id: "loading:\(path)"))
                    }
                }
                return
            }
            if kids.isEmpty && path != root {
                out.append(Row(content: .empty, depth: depth, id: "empty:\(path)"))
                return
            }
            for child in kids {
                out.append(Row(content: .node(child), depth: depth, id: child.path))
                if child.isDirectory && expandedPaths.contains(child.path) {
                    walk(child.path, depth: depth + 1)
                }
            }
        }
        walk(root, depth: 0)
        rows = out
    }

    // MARK: - File operations (todo: 檔案操作 — 長按選單)

    /// The root path, exposed for the drawer header's context menu.
    var rootPath: String { root }

    /// The directory containing `path` (never empty; "/" for a top-level path).
    static func parentPath(of path: String) -> String {
        var p = path
        while p.hasSuffix("/") { p.removeLast() }
        guard let idx = p.lastIndex(of: "/") else { return "/" }
        let parent = String(p[..<idx])
        return parent.isEmpty ? "/" : parent
    }

    /// Join a directory path and a name into a full path.
    static func join(_ parent: String, _ name: String) -> String {
        parent.hasSuffix("/") ? parent + name : parent + "/" + name
    }

    /// A new name is usable when it is non-empty and contains no path separator.
    static func isValidNewName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return !trimmed.isEmpty && !trimmed.contains("/")
    }

    func createFile(in parent: String, named name: String) async throws {
        try await engine.createFile(path: Self.join(parent, name))
        await refresh(parent)
    }

    func createDirectory(in parent: String, named name: String) async throws {
        try await engine.createDirectory(path: Self.join(parent, name))
        await refresh(parent)
    }

    /// Rename within the same directory (跨目錄移動放 Phase 8).
    func rename(_ file: RemoteFile, to newName: String) async throws {
        let parent = Self.parentPath(of: file.path)
        try await engine.rename(oldPath: file.path, newPath: Self.join(parent, newName))
        await refresh(parent)
    }

    /// 跨目錄移動（Phase 8）：rename 到目的地資料夾，名稱不變。
    func move(_ file: RemoteFile, toDirectory dest: String) async throws {
        try Self.validateDestination(file, dest: dest)
        try await engine.rename(oldPath: file.path, newPath: Self.join(dest, file.name))
        await refresh(Self.parentPath(of: file.path))
        await refresh(dest)
    }

    /// 跨目錄複製（Phase 8）：檔案讀寫複製；資料夾遞迴複製。
    func copy(_ file: RemoteFile, toDirectory dest: String) async throws {
        try Self.validateDestination(file, dest: dest)
        try await copyRecursive(file, toPath: Self.join(dest, file.name))
        await refresh(dest)
    }

    private func copyRecursive(_ file: RemoteFile, toPath: String) async throws {
        if file.isDirectory {
            try await engine.createDirectory(path: toPath)
            let entries = try await engine.listDirectory(path: file.path)
            for entry in entries {
                let child = RemoteFile(entry: entry, parentPath: file.path)
                try await copyRecursive(child, toPath: Self.join(toPath, child.name))
            }
        } else {
            let data = try await engine.readFile(path: file.path)
            try await engine.writeFile(path: toPath, data: data)
        }
    }

    enum DestinationError: LocalizedError {
        case sameDirectory, intoOwnSubtree
        var errorDescription: String? {
            switch self {
            case .sameDirectory: return "已經在這個資料夾裡了"
            case .intoOwnSubtree: return "不能移動或複製到自己的子資料夾裡"
            }
        }
    }

    static func validateDestination(_ file: RemoteFile, dest: String) throws {
        if parentPath(of: file.path) == dest { throw DestinationError.sameDirectory }
        if file.isDirectory && (dest == file.path || dest.hasPrefix(file.path + "/")) {
            throw DestinationError.intoOwnSubtree
        }
    }

    /// Sub-directories of `path` for the move/copy destination picker.
    func directories(in path: String) async throws -> [RemoteFile] {
        try await engine.listDirectory(path: path)
            .map { RemoteFile(entry: $0, parentPath: path) }
            .filter { $0.isDirectory }
            .sorted { Self.compare($0, $1) }
    }

    func delete(_ file: RemoteFile) async throws {
        let parent = Self.parentPath(of: file.path)
        try await engine.remove(path: file.path)
        if file.isDirectory { expandedPaths.remove(file.path) }
        await refresh(parent)
    }

    /// Re-list a directory after a mutation; collapsed directories just rebuild.
    func refresh(_ parent: String) async {
        children[parent] = nil
        if parent == root || expandedPaths.contains(parent) {
            await load(path: parent, isRoot: parent == root)
        } else {
            rebuild()
        }
    }

    /// Translate an SFTP / SSH error into a specific Chinese prompt for the
    /// file explorer (todo: 錯誤處理 — 權限不足、目錄不存在、SFTP 斷線).
    static func chineseError(_ error: Error) -> String {
        if let status = error as? SFTPStatusError {
            switch status.code {
            case .permissionDenied:
                return "權限不足，無法執行這個操作"
            case .noSuchFile:
                return "資料夾或檔案不存在"
            default:
                break
            }
        }
        if let client = error as? SFTPClient.SFTPClientError {
            switch client {
            case .notConnected, .channelClosed:
                return "SFTP 連線已斷開"
            default:
                return client.description
            }
        }
        return error.localizedDescription
    }
}
