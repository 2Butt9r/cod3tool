// EditorTabChunkedTests.swift
// Unit tests (todo: 單元測試): dirty-state transitions for EditorTab and
// ChunkedEditorTab, conflict detection (remoteChanged), chunked save flow:
// grew / shrunk / multi-chunk edits, unmodified chunks streamed from the
// remote file, unload refuses modified chunks, and save interruption never
// corrupts the original file.

import XCTest
import Cod3ToolCore
import Cod3ToolSSH
@testable import Cod3ToolApp

/// In-memory SFTP backend with append/truncate semantics and failure
/// injection, for ChunkedSaveCoordinator tests.
private final class ChunkedFakeSFTP: SFTPClientProtocol, @unchecked Sendable {
    /// path -> content bytes (append-aware)
    var files: [String: Data] = [:]
    /// path -> mtime seconds
    var mtimes: [String: UInt32] = [:]
    /// When set, writes to this exact path throw (save interruption).
    var failWriteTo: String?
    /// When true, rename throws (save interruption).
    var failRename = false
    /// Recorded (path, byte count, truncate) of every write call.
    var writeCalls: [(path: String, count: Int, truncate: Bool)] = []
    /// Recorded read requests: (path, offset, length).
    var readCalls: [(path: String, offset: UInt64, length: Int)] = []

    func list(_ path: String) async throws -> [RemoteEntry] { [] }

    func stat(_ path: String) async throws -> SFTPAttributes {
        guard files[path] != nil else {
            throw SFTPStatusError(code: .noSuchFile, message: "no such file")
        }
        var attrs = SFTPAttributes()
        attrs.size = UInt64(files[path]!.count)
        attrs.mtime = mtimes[path] ?? 0
        return attrs
    }

    func read(_ path: String, offset: UInt64, length: Int) async throws -> Data {
        readCalls.append((path, offset, length))
        guard let data = files[path] else {
            throw SFTPStatusError(code: .noSuchFile, message: "no such file")
        }
        let start = Int(offset)
        guard start < data.count else { return Data() }
        return data.subdata(in: start..<min(data.count, start + length))
    }

    func write(_ path: String, data: Data, truncate: Bool) async throws {
        writeCalls.append((path, data.count, truncate))
        if path == failWriteTo {
            throw SFTPStatusError(code: .failure, message: "injected write failure")
        }
        if truncate || files[path] == nil {
            files[path] = data
        } else {
            files[path]!.append(data)
        }
    }

    func mkdir(_ path: String) async throws {}

    func rename(_ old: String, _ new: String) async throws {
        if failRename {
            throw SFTPStatusError(code: .failure, message: "injected rename failure")
        }
        guard let data = files[old] else {
            throw SFTPStatusError(code: .noSuchFile, message: "no such file")
        }
        files[new] = data
        mtimes[new] = mtimes[old]
        files.removeValue(forKey: old)
    }

    func delete(_ path: String) async throws { files.removeValue(forKey: path) }
}

@MainActor
final class EditorTabChunkedTests: XCTestCase {

    // MARK: - EditorTab dirty-state transitions

    func testEditorTabDirtyTransitions() {
        let tab = EditorTab(path: "/home/user/notes.txt")
        XCTAssertFalse(tab.isDirty, "freshly created tab is clean")

        tab.markDirty()
        XCTAssertTrue(tab.isDirty, "markDirty sets dirty")

        let mtime = Date(timeIntervalSince1970: 1000)
        tab.applyLoaded(content: "remote content", remoteMTime: mtime, remoteSize: 14)
        XCTAssertFalse(tab.isDirty, "applyLoaded clears dirty")
        XCTAssertEqual(tab.content, "remote content")
        XCTAssertEqual(tab.lastKnownRemoteMTime, mtime)
        XCTAssertEqual(tab.lastKnownRemoteSize, 14)

        tab.markDirty()
        XCTAssertTrue(tab.isDirty)
    }

    func testEditorTabConflictDetection() {
        let known = Date(timeIntervalSince1970: 1000)
        let tab = EditorTab(path: "/f.txt", lastKnownRemoteMTime: known)

        XCTAssertFalse(tab.remoteChanged(sinceMTime: known), "same mtime: no conflict")
        XCTAssertFalse(tab.remoteChanged(sinceMTime: Date(timeIntervalSince1970: 999)),
                       "older remote mtime: no conflict")
        XCTAssertTrue(tab.remoteChanged(sinceMTime: Date(timeIntervalSince1970: 1001)),
                      "newer remote mtime: conflict")
        XCTAssertTrue(tab.remoteChanged(sinceMTime: nil),
                      "remote mtime vanished: conflict")

        let unknown = EditorTab(path: "/f.txt")
        XCTAssertFalse(unknown.remoteChanged(sinceMTime: Date()),
                       "no known mtime: cannot detect conflict")
    }

    // MARK: - ChunkedEditorTab dirty state / chunk table

    func testChunkTableLayout() {
        let tab = ChunkedEditorTab(path: "/big.log", totalSize: 10, chunkSize: 4)
        XCTAssertEqual(tab.chunks.count, 3)
        XCTAssertEqual(tab.chunks.map(\.originalOffset), [0, 4, 8])
        XCTAssertEqual(tab.chunks.map(\.originalLength), [4, 4, 2])
        XCTAssertEqual(tab.chunkIndex(forByteOffset: 0), 0)
        XCTAssertEqual(tab.chunkIndex(forByteOffset: 5), 1)
        XCTAssertEqual(tab.chunkIndex(forByteOffset: 9), 2)
        XCTAssertNil(tab.chunkIndex(forByteOffset: 10), "past EOF has no chunk")
        XCTAssertNil(tab.chunkIndex(forByteOffset: -1))
    }

    func testChunkedTabDirtyTransitions() {
        let tab = ChunkedEditorTab(path: "/big.log", totalSize: 12, chunkSize: 4)
        XCTAssertEqual(tab.chunks.count, 3)
        XCTAssertFalse(tab.isDirty, "fresh chunked tab is clean")
        XCTAssertFalse(tab.chunks[0].isLoaded)

        tab.load(chunkIndex: 0, content: "AAAA")
        XCTAssertFalse(tab.isDirty, "loading does not dirty the tab")
        XCTAssertTrue(tab.chunks[0].isLoaded)
        XCTAssertEqual(tab.chunks[0].loadedContent, "AAAA")

        tab.edit(chunkIndex: 0, newContent: "AA", newByteLength: 2)
        XCTAssertTrue(tab.isDirty, "edit dirties the tab")
        XCTAssertTrue(tab.chunks[0].isModified)
        XCTAssertEqual(tab.chunks[0].modifiedLength, 2)
        XCTAssertEqual(tab.chunks[0].currentLength, 2)

        tab.markChunksSaved()
        XCTAssertFalse(tab.isDirty, "markChunksSaved clears dirty")
        XCTAssertFalse(tab.chunks[0].isLoaded, "saved chunks drop loaded content")
        XCTAssertNil(tab.chunks[0].loadedContent)
        XCTAssertNil(tab.chunks[0].modifiedLength)
    }

    func testChunkedTabConflictDetection() {
        let known = Date(timeIntervalSince1970: 500)
        let tab = ChunkedEditorTab(path: "/big.log", totalSize: 8, chunkSize: 4)
        tab.lastKnownRemoteMTime = known

        XCTAssertFalse(tab.remoteChanged(sinceMTime: known))
        XCTAssertTrue(tab.remoteChanged(sinceMTime: Date(timeIntervalSince1970: 501)))
        XCTAssertTrue(tab.remoteChanged(sinceMTime: nil))
    }

    func testUnloadRefusesModifiedChunks() {
        let tab = ChunkedEditorTab(path: "/big.log", totalSize: 8, chunkSize: 4)
        tab.load(chunkIndex: 0, content: "AAAA")
        tab.load(chunkIndex: 1, content: "BBBB")

        // Unmodified chunk can be dropped and re-fetched.
        tab.unload(chunkIndex: 0)
        XCTAssertFalse(tab.chunks[0].isLoaded)
        XCTAssertNil(tab.chunks[0].loadedContent)

        // Modified chunk must NOT be dropped.
        tab.edit(chunkIndex: 1, newContent: "B", newByteLength: 1)
        tab.unload(chunkIndex: 1)
        XCTAssertTrue(tab.chunks[1].isLoaded, "modified chunk stays loaded")
        XCTAssertEqual(tab.chunks[1].loadedContent, "B")
        XCTAssertTrue(tab.isDirty)

        // Out-of-range index is a no-op.
        tab.unload(chunkIndex: 99)
    }

    // MARK: - Chunked save flow (grew / shrunk / multi-chunk / interruption)

    private func makeRemoteFile(_ text: String) -> (ChunkedFakeSFTP, String) {
        let fake = ChunkedFakeSFTP()
        let path = "/remote/data.bin"
        fake.files[path] = FileTextCodec.encode(text)
        fake.mtimes[path] = 1000
        return (fake, path)
    }

    /// Grew + shrunk + multi-chunk edit: chunk 0 grows, chunk 1 shrinks,
    /// chunk 2 stays unmodified and must be streamed from the remote file.
    func testChunkedSaveGrewShrunkMultiChunk() async throws {
        let (fake, path) = makeRemoteFile("AAAABBBBCCCC")
        let tab = ChunkedEditorTab(path: path, totalSize: 12, chunkSize: 4)
        tab.lastKnownRemoteMTime = Date(timeIntervalSince1970: 1000)

        tab.load(chunkIndex: 0, content: "AAAA")
        tab.edit(chunkIndex: 0, newContent: "AAAAAAA", newByteLength: 7) // grew
        tab.load(chunkIndex: 1, content: "BBBB")
        tab.edit(chunkIndex: 1, newContent: "B", newByteLength: 1)       // shrunk
        // chunk 2 untouched.

        let coordinator = ChunkedSaveCoordinator(sftp: fake)
        let written = try await coordinator.save(tab: tab)
        XCTAssertEqual(written, path)

        let expected = FileTextCodec.encode("AAAAAAABCCCC")
        XCTAssertEqual(fake.files[path], expected,
                       "grew/shrunk/multi-chunk edits reassemble in order")

        // Unmodified chunk 2 was streamed from the remote original.
        XCTAssertTrue(fake.readCalls.contains { $0.path == path && $0.offset == 8 },
                      "unmodified chunk read from its original offset")
        // Save cleared dirty state and dropped loaded content.
        XCTAssertFalse(tab.isDirty)
        XCTAssertTrue(tab.chunks.allSatisfy { !$0.isLoaded })
    }

    /// Unmodified chunks are fetched from the remote in at most readChunkBytes
    /// slices (never all at once).
    func testChunkedSaveStreamsUnmodifiedChunksInSlices() async throws {
        let (fake, path) = makeRemoteFile("AAAABBBBCCCC")
        let tab = ChunkedEditorTab(path: path, totalSize: 12, chunkSize: 4)
        tab.lastKnownRemoteMTime = Date(timeIntervalSince1970: 1000)

        let coordinator = ChunkedSaveCoordinator(sftp: fake, readChunkBytes: 2)
        _ = try await coordinator.save(tab: tab)

        let readsFromOriginal = fake.readCalls.filter { $0.path == path }
        XCTAssertFalse(readsFromOriginal.isEmpty, "unmodified chunks are read")
        XCTAssertTrue(readsFromOriginal.allSatisfy { $0.length <= 2 },
                      "reads are sliced to readChunkBytes")
        XCTAssertEqual(fake.files[path], FileTextCodec.encode("AAAABBBBCCCC"),
                       "no-edit save reproduces the original content")
    }

    /// Interruption during upload (write to tmp fails): the original file is
    /// untouched, the tmp file is cleaned up, and the tab keeps its edits.
    func testChunkedSaveInterruptedWriteKeepsOriginal() async throws {
        let (fake, path) = makeRemoteFile("AAAABBBBCCCC")
        let tab = ChunkedEditorTab(path: path, totalSize: 12, chunkSize: 4)
        tab.lastKnownRemoteMTime = Date(timeIntervalSince1970: 1000)
        tab.load(chunkIndex: 0, content: "AAAA")
        tab.edit(chunkIndex: 0, newContent: "AAAAAAA", newByteLength: 7)

        fake.failWriteTo = ChunkedSaveCoordinator.tempPath(of: path)
        let coordinator = ChunkedSaveCoordinator(sftp: fake)
        do {
            _ = try await coordinator.save(tab: tab)
            XCTFail("save should throw when upload is interrupted")
        } catch {
            // expected
        }

        XCTAssertEqual(fake.files[path], FileTextCodec.encode("AAAABBBBCCCC"),
                       "original file untouched after interrupted upload")
        XCTAssertNil(fake.files[ChunkedSaveCoordinator.tempPath(of: path)],
                     "tmp file cleaned up")
        XCTAssertTrue(tab.isDirty, "unsaved edits preserved")
    }

    /// Interruption during atomic replace (rename fails): same guarantees.
    func testChunkedSaveInterruptedRenameKeepsOriginal() async throws {
        let (fake, path) = makeRemoteFile("AAAABBBBCCCC")
        let tab = ChunkedEditorTab(path: path, totalSize: 12, chunkSize: 4)
        tab.lastKnownRemoteMTime = Date(timeIntervalSince1970: 1000)
        tab.load(chunkIndex: 1, content: "BBBB")
        tab.edit(chunkIndex: 1, newContent: "B", newByteLength: 1)

        fake.failRename = true
        let coordinator = ChunkedSaveCoordinator(sftp: fake)
        do {
            _ = try await coordinator.save(tab: tab)
            XCTFail("save should throw when rename is interrupted")
        } catch {
            // expected
        }

        XCTAssertEqual(fake.files[path], FileTextCodec.encode("AAAABBBBCCCC"),
                       "original file untouched after failed rename")
        XCTAssertNil(fake.files[ChunkedSaveCoordinator.tempPath(of: path)],
                     "tmp file cleaned up")
        XCTAssertTrue(tab.isDirty, "unsaved edits preserved")
    }

    /// Conflict check: remote changed since load -> save throws before any
    /// write, original untouched.
    func testChunkedSaveConflictThrows() async throws {
        let (fake, path) = makeRemoteFile("AAAABBBBCCCC")
        let tab = ChunkedEditorTab(path: path, totalSize: 12, chunkSize: 4)
        tab.lastKnownRemoteMTime = Date(timeIntervalSince1970: 1000)

        // Remote changed: newer mtime and different size.
        fake.mtimes[path] = 2000
        fake.files[path] = FileTextCodec.encode("AAAABBBBCCCCXX")

        let coordinator = ChunkedSaveCoordinator(sftp: fake)
        do {
            _ = try await coordinator.save(tab: tab)
            XCTFail("save should throw conflict")
        } catch let error as SaveError {
            XCTAssertEqual(error, .conflict)
        }

        XCTAssertTrue(fake.writeCalls.isEmpty, "no writes before conflict check")
        XCTAssertEqual(fake.files[path], FileTextCodec.encode("AAAABBBBCCCCXX"),
                       "remote original untouched")
    }

    /// Save-as writes a new sibling file and never touches the original.
    func testChunkedSaveAsNewDoesNotTouchOriginal() async throws {
        let (fake, path) = makeRemoteFile("AAAABBBBCCCC")
        let tab = ChunkedEditorTab(path: path, totalSize: 12, chunkSize: 4)
        tab.lastKnownRemoteMTime = Date(timeIntervalSince1970: 1000)
        tab.load(chunkIndex: 0, content: "AAAA")
        tab.edit(chunkIndex: 0, newContent: "AAAAAAA", newByteLength: 7)

        let coordinator = ChunkedSaveCoordinator(sftp: fake)
        let written = try await coordinator.save(tab: tab, resolution: .saveAsNew(name: "copy.txt"))
        XCTAssertEqual(written, "/remote/copy.txt")
        XCTAssertEqual(fake.files["/remote/copy.txt"],
                       FileTextCodec.encode("AAAAAAABBBBCCCC"))
        XCTAssertEqual(fake.files[path], FileTextCodec.encode("AAAABBBBCCCC"),
                       "original untouched by save-as")
    }
}