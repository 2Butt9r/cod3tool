// SFTEngine.swift
// Minimal SFTP surface used by the workspace folder picker (todo: 主畫面流程
// 2/2). SFTPClient conforms; tests can substitute a fake.

import Foundation
import Cod3ToolSSH

public protocol SFTEngine: Sendable {
    /// List the contents of a remote directory.
    func listDirectory(path: String) async throws -> [RemoteEntry]
    /// Create an empty file at `path`.
    func createFile(path: String) async throws
    /// Create a directory at `path`.
    func createDirectory(path: String) async throws
    /// Rename (move) a file or directory within the same directory.
    func rename(oldPath: String, newPath: String) async throws
    /// Remove a file or an empty directory.
    func remove(path: String) async throws
}

extension SFTPClient: SFTEngine {
    public func listDirectory(path: String) async throws -> [RemoteEntry] {
        try await list(path)
    }

    public func createFile(path: String) async throws {
        try await write(path, data: Data(), truncate: true)
    }

    public func createDirectory(path: String) async throws {
        try await mkdir(path)
    }

    public func rename(oldPath: String, newPath: String) async throws {
        try await rename(oldPath, newPath)
    }

    public func remove(path: String) async throws {
        try await remove(path)
    }
}
