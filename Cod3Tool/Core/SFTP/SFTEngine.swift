// SFTEngine.swift
// Minimal SFTP surface used by the workspace folder picker (todo: 主畫面流程
// 2/2). SFTPClient conforms; tests can substitute a fake.

import Foundation
import Cod3ToolSSH

public protocol SFTEngine: Sendable {
    /// List the contents of a remote directory.
    func listDirectory(path: String) async throws -> [RemoteEntry]
}

extension SFTPClient: SFTEngine {
    public func listDirectory(path: String) async throws -> [RemoteEntry] {
        try await list(path)
    }
}
