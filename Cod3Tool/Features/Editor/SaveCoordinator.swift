// SaveCoordinator.swift
// 儲存流程 (todo: 儲存流程): stat the remote file, compare mtime / size against
// what the tab last loaded/saved, and only check at save time — remote changes
// never update the display live. On conflict the caller must present exactly two
// options: overwrite, or save-as with a user-chosen name. The save-as name may
// not equal the original file name (blocked, user must pick another name).
// After a successful write the tab's dirty flag is cleared and its last-known
// remote mtime/size refreshed.
// Pure logic, no SwiftUI views (rules.md §3.4); unit-tested separately.

import Foundation
import Cod3ToolSSH
import Cod3ToolCore

/// What the user chose when a save conflict prompt appears. Only these two
/// resolutions exist (todo: 儲存流程 — 只給覆蓋或另存新檔兩個選項).
public enum SaveResolution: Equatable, Sendable {
    /// Overwrite the original file even though the remote changed.
    case overwrite
    /// Write to a new file in the same directory; `name` is the user-chosen
    /// file name. It must differ from the original file's name.
    case saveAsNew(name: String)
}

/// Performs the save flow for one `EditorTab` against an SFTP backend.
public final class SaveCoordinator: Sendable {
    private let sftp: SFTPClientProtocol

    public init(sftp: SFTPClientProtocol) {
        self.sftp = sftp
    }

    /// Save `tab`.
    ///
    /// - Checks the remote file only at save time (stat → compare mtime/size).
    ///   Remote changes never touch the display outside of this call.
    /// - `resolution == nil`: a plain save. If the remote changed, throws
    ///   `SaveError.conflict` so the UI can prompt the user.
    /// - `resolution == .overwrite`: skips the conflict check and writes.
    /// - `resolution == .saveAsNew(name:)`: validates the name (must differ
    ///   from the original file name, no separators, not empty) and writes to
    ///   the new path.
    ///
    /// On success the tab's `isDirty` is cleared and its last-known remote
    /// mtime/size updated from a fresh stat. Returns the path written to.
    @discardableResult
    public func save(tab: EditorTab, resolution: SaveResolution? = nil) async throws -> String {
        let targetPath: String
        switch resolution {
        case .overwrite:
            targetPath = tab.path
        case .saveAsNew(let name):
            try Self.validateSaveAsName(name, originalName: tab.name)
            targetPath = Self.siblingPath(of: tab.path, name: name)
        case .none:
            // Conflict check happens only here, only at save time.
            let attrs: SFTPAttributes?
            do {
                attrs = try await sftp.stat(tab.path)
            } catch let error as SFTPStatusError where error.code == .noSuchFile {
                attrs = nil // remote deleted / new file: nothing to conflict with
            }
            if let attrs, Self.remoteChanged(attrs: attrs,
                                  knownMTime: tab.lastKnownRemoteMTime,
                                  knownSize: tab.lastKnownRemoteSize) {
                throw SaveError.conflict
            }
            targetPath = tab.path
        }

        // UTF-8 為主 (rules.md §7): content is always stored as UTF-8 bytes.
        let data = FileTextCodec.encode(tab.content)
        try await sftp.write(targetPath, data: data, truncate: true)

        // Refresh the tab's baseline from the file we just wrote.
        let attrs = try await sftp.stat(targetPath)
        tab.isDirty = false
        tab.lastKnownRemoteMTime = attrs.mtime.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        tab.lastKnownRemoteSize = attrs.size.map { Int64($0) }
        return targetPath
    }

    /// True when the remote attributes differ from what the tab last knew:
    /// mtime strictly newer, or size different. An unknown baseline (never
    /// loaded with stats) means no conflict — there is nothing to compare.
    public static func remoteChanged(attrs: SFTPAttributes,
                                      knownMTime: Date?,
                                      knownSize: Int64?) -> Bool {
        if let known = knownMTime, let remote = attrs.mtime {
            if Date(timeIntervalSince1970: TimeInterval(remote)) > known { return true }
        }
        if let known = knownSize, let remote = attrs.size {
            if Int64(remote) != known { return true }
        }
        return false
    }

    /// Validate a user-chosen save-as file name: not empty, no path
    /// separators, and different from the original file's name (same name is
    /// blocked — the user must pick another name).
    public static func validateSaveAsName(_ name: String, originalName: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw SaveError.invalidSaveAsName }
        guard !trimmed.contains("/"), !trimmed.contains("\\") else {
            throw SaveError.invalidSaveAsName
        }
        guard trimmed != originalName else { throw SaveError.saveAsNameSameAsOriginal }
    }

    /// Path of a new file with `name` in the same directory as `path`.
    public static func siblingPath(of path: String, name: String) -> String {
        let dir = (path as NSString).deletingLastPathComponent
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if dir.isEmpty { return trimmed }
        return dir + "/" + trimmed
    }
}
public enum SaveError: Error, Equatable, CustomStringConvertible {
    /// The remote file changed (mtime newer or size different) since the tab
    /// last loaded/saved it. The UI must prompt: overwrite or save-as.
    case conflict
    /// The user-chosen save-as name equals the original file name; the user
    /// must pick a different name.
    case saveAsNameSameAsOriginal
    /// The save-as name is empty or contains a path separator.
    case invalidSaveAsName

    public var description: String {
        switch self {
        case .conflict: return "remote file changed since last load/save"
        case .saveAsNameSameAsOriginal: return "save-as name must differ from the original file name"
        case .invalidSaveAsName: return "invalid save-as file name"
        }
    }
}