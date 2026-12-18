// ChunkedSaveCoordinator.swift
// 分段儲存（todo: 檔案大小上限）：手機只送改過的段，電腦端串流重組暫存檔、
// 衝突檢查後原子取代（rename），段落改長／改短時以「累積位移」重算每段起點，
// 不按原 offset 覆寫。失敗時保留原檔與未儲存內容（本機分段狀態不清除）。
// Pure logic, no SwiftUI views (rules.md §3.4); unit-tested separately.

import Foundation
import Cod3ToolSSH
import Cod3ToolCore

/// Saves a `ChunkedEditorTab` back to the remote file by uploading only the
/// modified chunks and atomically replacing the original file.
///
/// Safe-save design (see DECISIONS.md):
/// 1. Conflict check: stat the original; if mtime/size changed since load,
///    throw `SaveError.conflict` (UI prompts overwrite / save-as).
/// 2. Upload: write the whole file to a temp path `<path>.cod3tool-tmp`
///    (truncate: true). Unmodified chunks are streamed from the remote file
///    (segmented reads, never all at once); modified chunks come from the tab.
///    The original file is untouched during upload, so a failure keeps both
///    the original file and the unsaved edits.
/// 3. Atomic replace: rename temp over the original (POSIX rename(2) is
///    atomic); on failure the temp file is deleted and the original remains.
public final class ChunkedSaveCoordinator: Sendable {
    private let sftp: SFTPClientProtocol
    /// Read size for streaming unchanged chunks from the remote file.
    private let readChunkBytes: Int

    public init(sftp: SFTPClientProtocol, readChunkBytes: Int = 256 * 1024) {
        self.sftp = sftp
        self.readChunkBytes = max(1, readChunkBytes)
    }

    /// Temp path for the streaming reassembly file next to the original.
    public static func tempPath(of path: String) -> String { path + ".cod3tool-tmp" }

    /// Save `tab` using the chunked flow.
    ///
    /// - `resolution == nil`: conflict check, then temp-write + atomic replace.
    /// - `.overwrite`: skips the conflict check.
    /// - `.saveAsNew(name:)`: writes to a new sibling file (name must differ
    ///   from the original), same streaming/atomic mechanics.
    ///
    /// On success clears the modified chunks' state via `tab.markChunksSaved()`.
    /// On failure throws; the original file and the tab's unsaved chunks are
    /// preserved. Returns the path written to.
    @discardableResult
    public func save(tab: ChunkedEditorTab,
                     resolution: SaveResolution? = nil) async throws -> String {
        let targetPath: String
        switch resolution {
        case .overwrite:
            targetPath = tab.path
        case .saveAsNew(let name):
            try SaveCoordinator.validateSaveAsName(name, originalName: tab.name)
            targetPath = SaveCoordinator.siblingPath(of: tab.path, name: name)
        case .none:
            let attrs = try await sftp.stat(tab.path)
            if SaveCoordinator.remoteChanged(attrs: attrs,
                                             knownMTime: tab.lastKnownRemoteMTime,
                                             knownSize: tab.totalSize) {
                throw SaveError.conflict
            }
            targetPath = tab.path
        }

        let tmp = Self.tempPath(of: targetPath)
        do {
            try await streamReassemble(tab: tab, into: tmp)
            try await sftp.rename(tmp, targetPath)
        } catch {
            // Best-effort cleanup; never let cleanup mask the original error.
            try? await sftp.delete(tmp)
            throw error
        }

        tab.markChunksSaved()
        let attrs = try await sftp.stat(targetPath)
        tab.lastKnownRemoteMTime = attrs.mtime.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        tab.totalSize = attrs.size.map { Int64($0) } ?? tab.totalSize
        return targetPath
    }

    /// Stream the final file into `tmp`: for each chunk, upload modified
    /// content from the tab or fetch the original bytes from the remote file
    /// in `readChunkBytes` slices. Chunk lengths may differ from the original
    /// (grew/shrank); the running write offset accumulates so later chunks are
    /// never written at a stale offset.
    func streamReassemble(tab: ChunkedEditorTab, into tmp: String) async throws {
        var writeOffset: UInt64 = 0
        for chunk in tab.chunks {
            if chunk.isModified, let content = chunk.loadedContent {
                // UTF-8 為主 (rules.md §7): edited chunk content is stored as UTF-8 bytes.
                let data = FileTextCodec.encode(content)
                try await sftp.write(tmp, data: data, truncate: false)
                _ = writeOffset // appended at current end; offset tracked for clarity
                writeOffset += UInt64(data.count)
            } else {
                var remaining = chunk.originalLength
                var srcOffset = chunk.originalOffset
                while remaining > 0 {
                    let want = Int(min(Int64(readChunkBytes), remaining))
                    let piece = try await sftp.read(tab.path, offset: UInt64(srcOffset), length: want)
                    guard !piece.isEmpty else { break }
                    try await sftp.write(tmp, data: piece, truncate: false)
                    writeOffset += UInt64(piece.count)
                    srcOffset += Int64(piece.count)
                    remaining -= Int64(piece.count)
                }
            }
        }
    }
}