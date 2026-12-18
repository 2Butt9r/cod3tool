// EditorTab.swift
// Tab models for the editor (rules.md §4.3): the window tab bar tabs ARE
// the file tabs — one tab = one file opened one way (editor / preview).
//   - EditorTab:        normal files, whole content held in one String.
//   - ChunkedEditorTab: large files, edited in chunks; the whole file is
//                       never loaded into a single `content` string.
// Pure logic, no SwiftUI views (rules.md §3.4); unit-tested separately.

import Foundation
import Combine

/// A tab holding one normal file. The entire file content lives in `content`.
public final class EditorTab: ObservableObject, Identifiable {
    /// Remote path of the file this tab edits. Also the stable tab identity:
    /// the same file opened the same way in one window is not duplicated (§4.3).
    public let path: String
    /// Display name = last path component (tab title is the file name).
    public let name: String

    /// Current (possibly edited) content. Empty string until loaded.
    @Published public var content: String
    /// True when `content` differs from what was last saved/loaded.
    @Published public var isDirty: Bool = false
    /// Remote mtime when `content` was last loaded/saved, for conflict checks.
    @Published public var lastKnownRemoteMTime: Date?
    /// Remote file size (bytes) when `content` was last loaded/saved.
    @Published public var lastKnownRemoteSize: Int64?

    public var id: String { path }

    public init(path: String,
                content: String = "",
                isDirty: Bool = false,
                lastKnownRemoteMTime: Date? = nil,
                lastKnownRemoteSize: Int64? = nil) {
        self.path = path
        self.name = (path as NSString).lastPathComponent
        self.content = content
        self.isDirty = isDirty
        self.lastKnownRemoteMTime = lastKnownRemoteMTime
        self.lastKnownRemoteSize = lastKnownRemoteSize
    }

    /// Replace content with freshly loaded remote data and clear dirty state.
    public func applyLoaded(content: String, remoteMTime: Date?, remoteSize: Int64) {
        self.content = content
        self.isDirty = false
        self.lastKnownRemoteMTime = remoteMTime
        self.lastKnownRemoteSize = remoteSize
    }

    /// Mark dirty after a local edit; content changes are the caller's job.
    public func markDirty() { isDirty = true }

    /// True when the remote file changed since we last loaded/saved it,
    /// i.e. a save would overwrite someone else's newer version.
    public func remoteChanged(sinceMTime remoteMTime: Date?) -> Bool {
        guard let known = lastKnownRemoteMTime else { return false }
        guard let remote = remoteMTime else { return true }
        return remote > known
    }
}

// MARK: - ChunkedEditorTab (large files)

/// One chunk of a large file: its original byte range in the file plus the
/// loaded/edited state. The chunk's original offset and length are immutable;
/// after an edit only `loadedContent` / `isModified` / `modifiedLength` change.
public struct FileChunk: Equatable, Sendable {
    /// Byte offset of this chunk's start in the original file.
    public let originalOffset: Int64
    /// Byte length of this chunk in the original file.
    public let originalLength: Int64
    /// True once the chunk's bytes have been fetched into `loadedContent`.
    public var isLoaded: Bool
    /// Loaded (and possibly edited) text of this chunk; nil while unloaded.
    public var loadedContent: String?
    /// True when `loadedContent` differs from the original bytes.
    public var isModified: Bool
    /// Byte length of `loadedContent` after an edit (grew/shrank); nil when
    /// unmodified.
    public var modifiedLength: Int64?

    public init(originalOffset: Int64, originalLength: Int64) {
        self.originalOffset = originalOffset
        self.originalLength = originalLength
        self.isLoaded = false
        self.loadedContent = nil
        self.isModified = false
        self.modifiedLength = nil
    }

    /// Byte length this chunk currently occupies (original or edited).
    public var currentLength: Int64 {
        isModified ? (modifiedLength ?? originalLength) : originalLength
    }
}

/// A tab for editing a large file in chunks. The whole file is never held in
/// a single `content` string; each chunk tracks its original offset/length,
/// whether it is loaded, its loaded content, whether it was modified, and the
/// modified length.
public final class ChunkedEditorTab: ObservableObject, Identifiable {
    public let path: String
    public let name: String
    /// Total size of the remote file in bytes (0 when unknown).
    @Published public var totalSize: Int64
    /// Chunk table in file order (chunk i covers the byte range starting at
    /// `chunks[i].originalOffset`).
    @Published public var chunks: [FileChunk]
    /// Remote mtime of the last load/save, for conflict checks.
    @Published public var lastKnownRemoteMTime: Date?

    public var id: String { path }

    /// True when at least one chunk was modified (unsaved changes exist).
    public var isDirty: Bool { chunks.contains { $0.isModified } }

    public init(path: String, totalSize: Int64, chunkSize: Int64) {
        self.path = path
        self.name = (path as NSString).lastPathComponent
        self.totalSize = totalSize
        self.chunks = Self.makeChunks(totalSize: totalSize, chunkSize: chunkSize)
    }

    /// Build the chunk table for a file of `totalSize` bytes split into
    /// `chunkSize`-byte chunks (last chunk may be shorter).
    static func makeChunks(totalSize: Int64, chunkSize: Int64) -> [FileChunk] {
        precondition(chunkSize > 0, "chunkSize must be positive")
        guard totalSize > 0 else { return [] }
        var result: [FileChunk] = []
        var offset: Int64 = 0
        while offset < totalSize {
            let length = min(chunkSize, totalSize - offset)
            result.append(FileChunk(originalOffset: offset, originalLength: length))
            offset += length
        }
        return result
    }

    /// Index of the chunk covering byte offset `offset`, or nil when the file
    /// is empty / the offset is out of range.
    public func chunkIndex(forByteOffset offset: Int64) -> Int? {
        guard offset >= 0, offset < totalSize else { return nil }
        for (i, chunk) in chunks.enumerated() where offset >= chunk.originalOffset {
            if offset < chunk.originalOffset + chunk.originalLength { return i }
        }
        return chunks.count - 1
    }

    /// Mark chunk `index` loaded with freshly fetched content (unmodified).
    public func load(chunkIndex index: Int, content: String) {
        guard chunks.indices.contains(index) else { return }
        chunks[index].isLoaded = true
        chunks[index].loadedContent = content
        chunks[index].isModified = false
        chunks[index].modifiedLength = nil
    }

    /// Apply a local edit to chunk `index`: replace its loaded content and
    /// record the new byte length.
    public func edit(chunkIndex index: Int, newContent: String, newByteLength: Int64) {
        guard chunks.indices.contains(index) else { return }
        chunks[index].isLoaded = true
        chunks[index].loadedContent = newContent
        chunks[index].isModified = true
        chunks[index].modifiedLength = newByteLength
    }

    /// Drop a chunk's loaded content (e.g. scrolled out of view). Unmodified
    /// chunks can be re-fetched from the remote file; modified chunks must not
    /// be dropped here (the caller keeps them or saves first).
    public func unload(chunkIndex index: Int) {
        guard chunks.indices.contains(index) else { return }
        guard !chunks[index].isModified else { return }
        chunks[index].isLoaded = false
        chunks[index].loadedContent = nil
    }

    /// True when the remote file changed since the last load/save.
    public func remoteChanged(sinceMTime remoteMTime: Date?) -> Bool {
        guard let known = lastKnownRemoteMTime else { return false }
        guard let remote = remoteMTime else { return true }
        return remote > known
    }

    /// Clear modified state after a successful chunked save: every chunk is
    /// back in sync with the remote file (unmodified, content dropped so it
    /// can be re-fetched on demand).
    public func markChunksSaved() {
        for i in chunks.indices {
            chunks[i].isLoaded = false
            chunks[i].loadedContent = nil
            chunks[i].isModified = false
            chunks[i].modifiedLength = nil
        }
    }
}

// MARK: - Open policy (檔案大小上限)

/// Decides how a file is opened based on the user's size limit (default
/// 1 MB = 1024 KB):
/// - under the limit: normal editing (`EditorTab`);
/// - over the limit: warn first, default to read-only preview; the user may
///   explicitly opt into chunked editing (`ChunkedEditorTab`, 256 KB chunks).
public enum EditorOpenPolicy: Equatable, Sendable {
    case normal
    case overLimitReadOnlyPreview
    case overLimitChunkedEditing
}

public enum FileOpenPolicy {
    /// True when the file exceeds the configured size limit.
    public static func exceedsLimit(sizeBytes: Int64, limitBytes: Int64) -> Bool {
        sizeBytes > limitBytes
    }

    /// The default open mode for a file of `sizeBytes` under `limitBytes`.
    public static func defaultOpen(sizeBytes: Int64, limitBytes: Int64) -> EditorOpenPolicy {
        exceedsLimit(sizeBytes: sizeBytes, limitBytes: limitBytes)
            ? .overLimitReadOnlyPreview
            : .normal
    }
}