// RemoteFile.swift
// Data model for the file explorer (todo: SFTP 資料模型). One entry of a
// remote directory listing, as shown in the drawer's file tree.
// Core must not import SwiftUI/UIKit (rules.md §3.4); Foundation only.

import Foundation
import Cod3ToolSSH

/// A single remote file or directory.
///
/// `path` is the full absolute path on the computer; `name` is the last
/// path component (what the tree row displays).
public struct RemoteFile: Identifiable, Codable, Sendable, Equatable, Hashable {
    /// Full absolute remote path, e.g. "/Users/me/project/main.swift".
    public let path: String
    /// Last path component, e.g. "main.swift".
    public var name: String
    /// True for directories (tree nodes that can expand).
    public var isDirectory: Bool
    /// File size in bytes; nil when the server did not report it.
    public var size: UInt64?
    /// Last modification time; nil when the server did not report it.
    public var mtime: Date?
    /// Unix permission bits as a symbolic string, e.g. "rwxr-xr-x";
    /// empty string when the server did not report them.
    public var permissions: String

    public init(path: String,
                name: String,
                isDirectory: Bool,
                size: UInt64?,
                mtime: Date?,
                permissions: String) {
        self.path = path
        self.name = name
        self.isDirectory = isDirectory
        self.size = size
        self.mtime = mtime
        self.permissions = permissions
    }

    /// The tree row's identity is its full path.
    public var id: String { path }

    /// File extension without the dot ("swift"); empty for directories
    /// and extension-less files. Used by the tree to pick file icons.
    public var fileExtension: String {
        isDirectory ? "" : (name as NSString).pathExtension
    }
}

extension RemoteFile {
    /// Build a `RemoteFile` from a raw SFTP listing entry. `parentPath`
    /// is the directory that was listed (already canonicalized).
    public init(entry: RemoteEntry, parentPath: String) {
        let child = parentPath.hasSuffix("/") ? parentPath + entry.name : parentPath + "/" + entry.name
        self.init(
            path: child,
            name: entry.name,
            isDirectory: entry.isDirectory,
            size: entry.size,
            mtime: entry.mtime.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            permissions: Self.symbolicPermissions(entry.permissions)
        )
    }

    /// Format raw permission bits as a symbolic string like "rwxr-xr-x".
    /// Returns "" when no bits were reported.
    public static func symbolicPermissions(_ mode: UInt32?) -> String {
        guard let mode else { return "" }
        let bits: [(UInt32, String)] = [
            (0o400, "r"), (0o200, "w"), (0o100, "x"),
            (0o040, "r"), (0o020, "w"), (0o010, "x"),
            (0o004, "r"), (0o002, "w"), (0o001, "x")
        ]
        return bits.map { mode & $0.0 != 0 ? $0.1 : "-" }.joined()
    }
}
