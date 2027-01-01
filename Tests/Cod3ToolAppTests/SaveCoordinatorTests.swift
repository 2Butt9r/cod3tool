// SaveCoordinatorTests.swift
// Unit tests for the save flow (todo: 儲存流程): stat compares mtime/size,
// conflict prompts with exactly two resolutions (overwrite / save-as),
// save-as name may not equal the original name, write clears dirty state.

import XCTest
import Cod3ToolSSH
@testable import Cod3ToolApp

/// In-memory SFTP backend for tests: records writes, serves stats.
private final class FakeSFTP: SFTPClientProtocol, @unchecked Sendable {
    /// path -> (content bytes, mtime seconds)
    var files: [String: (data: Data, mtime: UInt32)] = [:]
    var statCount = 0
    var writeCount = 0

    func list(_ path: String) async throws -> [RemoteEntry] { [] }

    func stat(_ path: String) async throws -> SFTPAttributes {
        statCount += 1
        guard let f = files[path] else {
            throw SFTPStatusError(code: .noSuchFile, message: "no such file")
        }
        var attrs = SFTPAttributes()
        attrs.size = UInt64(f.data.count)
        attrs.mtime = f.mtime
        return attrs
    }

    func read(_ path: String, offset: UInt64, length: Int) async throws -> Data {
        guard let f = files[path] else {
            throw SFTPStatusError(code: .noSuchFile, message: "no such file")
        }
        let start = Int(offset)
        guard start < f.data.count else { return Data() }
        return f.data.subdata(in: start..<min(f.data.count, start + length))
    }

    func write(_ path: String, data: Data, truncate: Bool) async throws {
        writeCount += 1
        files[path] = (data, UInt32(Date().timeIntervalSince1970))
    }

    func mkdir(_ path: String) async throws {}
    func rename(_ old: String, _ new: String) async throws {}
    func delete(_ path: String) async throws { files.removeValue(forKey: path) }
}

final class SaveCoordinatorTests: XCTestCase {

    private func makeTab(path: String = "/home/user/notes.txt",
                         content: String = "hello",
                         mtime: Date? = nil,
                         size: Int64? = nil) -> EditorTab {
        EditorTab(path: path, content: content, isDirty: true,
                  lastKnownRemoteMTime: mtime, lastKnownRemoteSize: size)
    }

    private func assertThrows<T: Error & Equatable>(_ expected: T,
                                                    _ expression: () async throws -> Void,
                                                    file: StaticString = #filePath,
                                                    line: UInt = #line) async {
        do {
            try await expression()
            XCTFail("expected \(expected) to be thrown", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? T, expected, file: file, line: line)
        }
    }

    // MARK: 1. Plain save with no conflict writes and clears dirty

    func testSaveWritesContentAndClearsDirty() async throws {
        let sftp = FakeSFTP()
        let coord = SaveCoordinator(sftp: sftp)
        let tab = makeTab()
        let written = try await coord.save(tab: tab)
        XCTAssertEqual(written, "/home/user/notes.txt")
        XCTAssertEqual(sftp.files["/home/user/notes.txt"]?.data, Data("hello".utf8))
        XCTAssertFalse(tab.isDirty, "save must clear the dirty flag")
        XCTAssertEqual(tab.lastKnownRemoteSize, Int64(5))
        XCTAssertNotNil(tab.lastKnownRemoteMTime)
    }

    // MARK: 2. Conflict detection: mtime newer / size different

    func testSaveThrowsConflictWhenRemoteMTimeNewer() async {
        let sftp = FakeSFTP()
        sftp.files["/home/user/notes.txt"] = (Data("remote".utf8), 2000)
        let coord = SaveCoordinator(sftp: sftp)
        let tab = makeTab(mtime: Date(timeIntervalSince1970: 1000))
        await assertThrows(SaveError.conflict) {
            _ = try await coord.save(tab: tab)
        }
        XCTAssertEqual(sftp.writeCount, 0, "conflict must block the write")
    }

    func testSaveThrowsConflictWhenRemoteSizeDiffers() async {
        let sftp = FakeSFTP()
        sftp.files["/home/user/notes.txt"] = (Data("abcdef".utf8), 1000)
        let coord = SaveCoordinator(sftp: sftp)
        let tab = makeTab(mtime: Date(timeIntervalSince1970: 1000), size: 5)
        await assertThrows(SaveError.conflict) {
            _ = try await coord.save(tab: tab)
        }
        XCTAssertEqual(sftp.writeCount, 0)
    }

    func testSaveSucceedsWhenRemoteMatchesBaseline() async throws {
        let sftp = FakeSFTP()
        sftp.files["/home/user/notes.txt"] = (Data("hello".utf8), 1000)
        let coord = SaveCoordinator(sftp: sftp)
        let tab = makeTab(mtime: Date(timeIntervalSince1970: 1000), size: 5)
        let written = try await coord.save(tab: tab)
        XCTAssertEqual(written, "/home/user/notes.txt")
        XCTAssertEqual(sftp.writeCount, 1)
    }

    // MARK: 3. Conflict resolutions: overwrite / save-as only

    func testOverwriteResolutionSkipsConflictCheckAndWrites() async throws {
        let sftp = FakeSFTP()
        sftp.files["/home/user/notes.txt"] = (Data("remote".utf8), 2000)
        let coord = SaveCoordinator(sftp: sftp)
        let tab = makeTab(mtime: Date(timeIntervalSince1970: 1000))
        let written = try await coord.save(tab: tab, resolution: .overwrite)
        XCTAssertEqual(written, "/home/user/notes.txt")
        XCTAssertEqual(sftp.files["/home/user/notes.txt"]?.data, Data("hello".utf8))
        XCTAssertFalse(tab.isDirty)
    }

    func testSaveAsWithDifferentNameWritesSiblingFile() async throws {
        let sftp = FakeSFTP()
        let coord = SaveCoordinator(sftp: sftp)
        let tab = makeTab()
        let written = try await coord.save(tab: tab, resolution: .saveAsNew(name: "notes-copy.txt"))
        XCTAssertEqual(written, "/home/user/notes-copy.txt")
        XCTAssertEqual(sftp.files["/home/user/notes-copy.txt"]?.data, Data("hello".utf8))
        XCTAssertNil(sftp.files["/home/user/notes.txt"])
    }

    func testSaveAsWithSameNameAsOriginalIsBlocked() async {
        let sftp = FakeSFTP()
        let coord = SaveCoordinator(sftp: sftp)
        let tab = makeTab()
        await assertThrows(SaveError.saveAsNameSameAsOriginal) {
            _ = try await coord.save(tab: tab, resolution: .saveAsNew(name: "notes.txt"))
        }
        XCTAssertEqual(sftp.writeCount, 0, "same-name save-as must be blocked")
    }

    func testSaveAsRejectsEmptyNameAndPathSeparators() async {
        let sftp = FakeSFTP()
        let coord = SaveCoordinator(sftp: sftp)
        let tab = makeTab()
        await assertThrows(SaveError.invalidSaveAsName) {
            _ = try await coord.save(tab: tab, resolution: .saveAsNew(name: "   "))
        }
        await assertThrows(SaveError.invalidSaveAsName) {
            _ = try await coord.save(tab: tab, resolution: .saveAsNew(name: "sub/x.txt"))
        }
        XCTAssertEqual(sftp.writeCount, 0)
    }

    // MARK: 4. remoteChanged helper

    func testRemoteChangedHelper() {
        var attrs = SFTPAttributes()
        attrs.mtime = 2000
        attrs.size = 10
        let known = Date(timeIntervalSince1970: 1000)
        XCTAssertTrue(SaveCoordinator.remoteChanged(attrs: attrs, knownMTime: known, knownSize: 10))
        // Same mtime and same size as baseline = unchanged.
        var same = SFTPAttributes()
        same.mtime = 1000
        same.size = 5
        XCTAssertFalse(SaveCoordinator.remoteChanged(attrs: same, knownMTime: known, knownSize: 5))
        // Unknown baseline = nothing to compare = no conflict.
        XCTAssertFalse(SaveCoordinator.remoteChanged(attrs: attrs, knownMTime: nil, knownSize: nil))
    }
}