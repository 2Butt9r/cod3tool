// FolderPickerViewModel.swift
// Drives the post-connection workspace folder picker (todo: 主畫面流程 2/2):
// SFTP directory browsing (no ".." row, no disk roots — the top of the list
// is the SFTP root, which is the agent's workspace jail) plus the recently
// opened folders table. The chosen folder becomes the workspace root.

import Foundation
import Combine
import Cod3ToolSSH

@MainActor
final class FolderPickerViewModel: ObservableObject {
    @Published private(set) var currentPath: String
    @Published private(set) var folders: [RemoteEntry] = []
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var recents: [String] = []

    private let engine: SFTEngine
    private let store: WorkspaceStore
    private let hostId: String

    /// Called on the main actor when the user picks a workspace root.
    var onSelect: ((String) -> Void)?

    init(engine: SFTEngine, store: WorkspaceStore, hostId: String, startPath: String = "/") {
        self.engine = engine
        self.store = store
        self.hostId = hostId
        self.currentPath = startPath
        self.recents = store.recentFolders(hostId: hostId)
    }

    func loadCurrent() {
        Task { await load(path: currentPath) }
    }

    func enter(_ folder: RemoteEntry) {
        Task { await load(path: Self.join(currentPath, folder.name)) }
    }

    /// Choose the current folder as the workspace root.
    func openCurrent() {
        commit(currentPath)
    }

    /// Choose a recently opened folder directly.
    func openRecent(_ path: String) {
        commit(path)
    }

    func removeRecent(_ path: String) {
        store.removeRecent(hostId: hostId, path: path)
        recents = store.recentFolders(hostId: hostId)
    }

    private func commit(_ path: String) {
        store.setLastRoot(hostId: hostId, path: path)
        store.addRecent(hostId: hostId, path: path)
        recents = store.recentFolders(hostId: hostId)
        onSelect?(path)
    }

    private func load(path: String) async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let entries = try await engine.listDirectory(path: path)
            folders = entries
                .filter { $0.isDirectory }
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            currentPath = path
        } catch {
            errorMessage = "讀取資料夾失敗：\(Self.chineseError(error))"
        }
    }

    static func join(_ dir: String, _ name: String) -> String {
        if dir.hasSuffix("/") { return dir + name }
        return dir + "/" + name
    }

    static func chineseError(_ error: Error) -> String {
        if let sftp = error as? SFTPClient.SFTPClientError {
            return sftp.description
        }
        return error.localizedDescription
    }
}
