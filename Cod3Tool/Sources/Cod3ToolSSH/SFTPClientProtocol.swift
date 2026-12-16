//
//  SFTPClientProtocol.swift
//  Cod3ToolSSH
//
//  Platform-agnostic SFTP surface (rules.md §3.4): the app and tests depend
//  on this protocol, never on the concrete `SFTPClient`. The SFTP server is
//  provided by the computer side (Cod3ToolAgent); any transport that can
//  reach it (SSH channel, relay, future Kotlin client) is a valid
//  implementation.
//

import Foundation

/// The file operations the app needs from the computer-side SFTP server.
/// Every operation is `async`; failures surface as thrown errors
/// (`SFTPStatusError` for server-reported SSH_FXP_STATUS failures).
public protocol SFTPClientProtocol: Sendable {
    /// List the direct children of a directory (".", ".." filtered out).
    func list(_ path: String) async throws -> [RemoteEntry]

    /// Stat a file or directory; returns size / permissions / mtime when
    /// the server reports them.
    func stat(_ path: String) async throws -> SFTPAttributes

    /// Read up to `length` bytes starting at `offset`. Returns fewer bytes
    /// at end of file.
    func read(_ path: String, offset: UInt64, length: Int) async throws -> Data

    /// Write `data` to `path`, creating the file if needed. With
    /// `truncate == true` the file is truncated to zero length first.
    func write(_ path: String, data: Data, truncate: Bool) async throws

    /// Create a directory with permissions 0o755.
    func mkdir(_ path: String) async throws

    /// Rename (move) a file or directory.
    func rename(_ old: String, _ new: String) async throws

    /// Remove a file or empty directory.
    func delete(_ path: String) async throws
}

extension SFTPClientProtocol {
    /// Convenience overload: write without truncation.
    public func write(_ path: String, data: Data) async throws {
        try await write(path, data: data, truncate: false)
    }
}
