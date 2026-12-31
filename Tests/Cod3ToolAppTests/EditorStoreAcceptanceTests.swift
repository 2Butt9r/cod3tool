// EditorStoreAcceptanceTests.swift
// Acceptance test for the editor binding todo (驗收): open 5 files and switch
// between them, edit → save → reopen keeps content consistent, and a remote
// change after load triggers the conflict path (SaveError.conflict, which the
// UI surfaces as the 覆寫/另存新檔 prompt in EditorTabContent).

import XCTest
import Cod3ToolSSH
@testable import Cod3ToolApp

/// In-memory SFTP backend, same pattern as SaveCoordinatorTests.
private final class FakeSFTP: SFTPClientProtocol, @unchecked Sendable {
    /// path -> (content bytes, mtime seconds)
    var files: [String: (data: Data, mtime: UInt32)] = [:]

    func list(_ path: String) async throws -> [RemoteEntry] { [] }

    func stat(_ path: String) async throws -> SFTPAttributes {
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
        files[path] = (data, UInt32(Date().timeIntervalSince1970))
    }

    func mkdir(_ path: String) async throws {}
    func rename(_ old: String, _ new: String) async throws {}
    func delete(_ path: String) async throws { files.removeValue(forKey: path) }
}

@MainActor
final class EditorStoreAcceptanceTests: XCTestCase {

    private func makeStore(_ sftp: FakeSFTP) -> EditorStore {
        EditorStore(sftp: sftp)
    }

    private func editorTab(_ path: String) -> OpenFileTab {
        OpenFileTab(path: path, name: (path as NSString).lastPathComponent, mode: .editor)
    }

    /// Poll until the store reports loaded content (or a load error) for the tab.
    /// All seeded files are non-empty, so "content non-empty or loadErrors set"
    /// is a reliable completion signal (editor(for:) registers an empty editor
    /// synchronously before the load Task runs).
    private func waitForLoad(store: EditorStore, tabID: String, timeout: TimeInterval = 5.0) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if store.loadErrors[tabID] != nil { return }
            if let editor = store.editors[tabID], !editor.content.isEmpty { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("tab \(tabID) never finished loading")
    }

    // MARK: 1. Open 5 files, switch between them — each tab shows its own content

    func testOpenFiveFilesAndSwitchBetweenThem() async throws {
        let sftp = FakeSFTP()
        let base = UInt32(Date().timeIntervalSince1970)
        for i in 1...5 {
            sftp.files["/home/user/file\(i).txt"] =
                ("content-\(i)".data(using: .utf8)!, base)
        }
        let store = makeStore(sftp)

        // Open all 5 tabs (switching = requesting each editor in turn).
        var editors: [EditorTab] = []
        for i in 1...5 {
            let tab = editorTab("/home/user/file\(i).txt")
            let editor = store.editor(for: tab)
            await waitForLoad(store: store, tabID: tab.id)
            XCTAssertEqual(editor.content, "content-\(i)")
            XCTAssertNil(store.loadErrors[tab.id])
            XCTAssertFalse(editor.isDirty)
            editors.append(editor)
        }

        // Re-opening the same file returns the same editor (no duplicates).
        let again = store.editor(for: editorTab("/home/user/file3.txt"))
        XCTAssertTrue(editors[2] === again)
        XCTAssertEqual(store.editors.count, 5)
    }

    // MARK: 2. Edit → save → reopen keeps content consistent

    func testEditSaveReopenContentConsistent() async throws {
        let sftp = FakeSFTP()
        let base = UInt32(Date().timeIntervalSince1970)
        sftp.files["/home/user/notes.txt"] = ("original".data(using: .utf8)!, base)
        let store = makeStore(sftp)

        let tab = editorTab("/home/user/notes.txt")
        _ = store.editor(for: tab)
        await waitForLoad(store: store, tabID: tab.id)

        // Simulate an edit in the UI binding, then save.
        store.editors[tab.id]?.content = "edited line 1\nedited line 2"
        store.editors[tab.id]?.markDirty()
        XCTAssertTrue(store.editors[tab.id]!.isDirty)
        try await store.save(tabID: tab.id)

        // Close the tab (discard drops state), then reopen: content must match.
        store.discard(tabID: tab.id)
        XCTAssertNil(store.editors[tab.id])
        let reopened = store.editor(for: tab)
        await waitForLoad(store: store, tabID: tab.id)
        XCTAssertEqual(reopened.content, "edited line 1\nedited line 2")
        XCTAssertFalse(reopened.isDirty)
        XCTAssertEqual(sftp.files["/home/user/notes.txt"]?.data,
                       "edited line 1\nedited line 2".data(using: .utf8))
    }

    // MARK: 3. Remote changed after load → save throws conflict (UI prompt path)

    func testRemoteChangeAfterLoadTriggersConflict() async throws {
        let sftp = FakeSFTP()
        let base = UInt32(Date().timeIntervalSince1970)
        sftp.files["/home/user/shared.txt"] = ("v1".data(using: .utf8)!, base)
        let store = makeStore(sftp)

        let tab = editorTab("/home/user/shared.txt")
        _ = store.editor(for: tab)
        await waitForLoad(store: store, tabID: tab.id)

        // Remote gets modified by someone else after we loaded (newer mtime).
        sftp.files["/home/user/shared.txt"] = ("v2-by-other".data(using: .utf8)!, base + 100)

        do {
            try await store.save(tabID: tab.id)
            XCTFail("expected SaveError.conflict when remote changed")
        } catch SaveError.conflict {
            // Expected: EditorTabContent surfaces the 覆寫/另存新檔 prompt.
        }

        // Explicit overwrite resolution wins and refreshes the baseline.
        try await store.save(tabID: tab.id, resolution: .overwrite)
        XCTAssertEqual(sftp.files["/home/user/shared.txt"]?.data,
                       "v1".data(using: .utf8))
        XCTAssertNotNil(store.editors[tab.id]?.lastKnownRemoteMTime)
    }
}

