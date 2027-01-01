// FileTreeViewModelTests.swift
// Unit tests for the file-tree operations (todo: 檔案操作 — 長按選單):
// create file / folder, same-directory rename, delete, and path helpers.

import XCTest
import Cod3ToolSSH
@testable import Cod3ToolApp

/// Records every mutation instead of touching a real SFTP server.
private final class FakeSFTEngine: SFTEngine, @unchecked Sendable {
    var listing: [String: [RemoteEntry]] = [:]
    var createdFiles: [String] = []
    var createdDirectories: [String] = []
    var renames: [(old: String, new: String)] = []
    var removed: [String] = []
    /// Every path passed to listDirectory, in order. Perf tests assert lazy
    /// loading: only the root and expanded folders should be listed.
    var listedPaths: [String] = []
    /// Paths that should throw on listDirectory (path → error), for error
    /// handling tests (權限不足 / 目錄不存在 / SFTP 斷線).
    var listErrors: [String: Error] = [:]

    func listDirectory(path: String) async throws -> [RemoteEntry] {
        listedPaths.append(path)
        if let error = listErrors[path] { throw error }
        return listing[path] ?? []
    }

    func createFile(path: String) async throws {
        createdFiles.append(path)
        // Mutate the in-memory listing so a following re-list (refresh) reflects
        // the new file — acceptance: 新增後列表即時更新.
        let (parent, name) = Self.parentName(path)
        listing[parent, default: []].append(
            RemoteEntry(name: name, isDirectory: false, size: 0, mtime: nil, permissions: nil))
    }

    func createDirectory(path: String) async throws {
        createdDirectories.append(path)
        let (parent, name) = Self.parentName(path)
        listing[parent, default: []].append(
            RemoteEntry(name: name, isDirectory: true, size: nil, mtime: nil, permissions: nil))
    }

    func rename(oldPath: String, newPath: String) async throws {
        renames.append((oldPath, newPath))
        let (oldParent, oldName) = Self.parentName(oldPath)
        let (newParent, newName) = Self.parentName(newPath)
        let old = listing[oldParent]?.first(where: { $0.name == oldName })
        listing[oldParent]?.removeAll { $0.name == oldName }
        let dir = old?.isDirectory ?? false
        listing[newParent, default: []].append(
            RemoteEntry(name: newName, isDirectory: dir, size: dir ? nil : 0,
                        mtime: nil, permissions: old?.permissions))
    }

    var fileData: [String: Data] = [:]
    func readFile(path: String) async throws -> Data { fileData[path] ?? Data() }
    func writeFile(path: String, data: Data) async throws {
        fileData[path] = data
        let (parent, name) = Self.parentName(path)
        listing[parent, default: []].append(
            RemoteEntry(name: name, isDirectory: false, size: UInt64(data.count), mtime: nil, permissions: nil))
    }

    func remove(path: String) async throws {
        removed.append(path)
        let (parent, name) = Self.parentName(path)
        listing[parent]?.removeAll { $0.name == name }
    }

    /// Split a full path into its containing directory and final component.
    static func parentName(_ path: String) -> (parent: String, name: String) {
        var p = path
        while p.hasSuffix("/") { p.removeLast() }
        guard let idx = p.lastIndex(of: "/") else { return ("/", p) }
        let parent = String(p[..<idx])
        let name = String(p[p.index(after: idx)...])
        return (parent.isEmpty ? "/" : parent, name)
    }
}

private func entry(_ name: String, dir: Bool = false) -> RemoteEntry {
    RemoteEntry(name: name, isDirectory: dir, size: dir ? nil : 4, mtime: nil, permissions: nil)
}

/// The RemoteFile values in the node rows (skips .loading / .empty).
private func nodeFiles(_ rows: [FileTreeViewModel.Row]) -> [RemoteFile] {
    rows.compactMap { row in
        if case .node(let f) = row.content { return f }
        return nil
    }
}

@MainActor
final class FileTreeViewModelTests: XCTestCase {
    // MARK: Path helpers

    func testParentPathStripsLastComponent() {
        XCTAssertEqual(FileTreeViewModel.parentPath(of: "/a/b/c.txt"), "/a/b")
        XCTAssertEqual(FileTreeViewModel.parentPath(of: "/a/b/"), "/a")
        XCTAssertEqual(FileTreeViewModel.parentPath(of: "/top.txt"), "/")
    }

    func testJoinHandlesTrailingSlash() {
        XCTAssertEqual(FileTreeViewModel.join("/a/b", "c.txt"), "/a/b/c.txt")
        XCTAssertEqual(FileTreeViewModel.join("/a/b/", "c.txt"), "/a/b/c.txt")
        XCTAssertEqual(FileTreeViewModel.join("/", "c.txt"), "/c.txt")
    }

    func testIsValidNewNameRejectsEmptyAndPathSeparators() {
        XCTAssertTrue(FileTreeViewModel.isValidNewName("notes.txt"))
        XCTAssertTrue(FileTreeViewModel.isValidNewName("  notes.txt  "))
        XCTAssertFalse(FileTreeViewModel.isValidNewName("   "))
        XCTAssertFalse(FileTreeViewModel.isValidNewName("a/b"))
    }

    // MARK: Sorting (todo: 排序 — 固定資料夾在前、檔案在後，兩組內依名稱)

    func testComparePutsFoldersBeforeFiles() {
        let folder = RemoteFile(path: "/root/z", name: "z",
                                isDirectory: true, size: nil, mtime: nil, permissions: "")
        let file = RemoteFile(path: "/root/a", name: "a",
                              isDirectory: false, size: 4, mtime: nil, permissions: "")
        XCTAssertTrue(FileTreeViewModel.compare(folder, file))
        XCTAssertFalse(FileTreeViewModel.compare(file, folder))
    }

    func testCompareSortsEachGroupByNameCaseInsensitively() {
        func make(_ n: String, dir: Bool) -> RemoteFile {
            RemoteFile(path: "/root/\(n)", name: n, isDirectory: dir,
                       size: dir ? nil : 4, mtime: nil, permissions: "")
        }
        let folders = [make("zeta", dir: true), make("Alpha", dir: true), make("mid", dir: true)]
            .sorted { FileTreeViewModel.compare($0, $1) }
        XCTAssertEqual(folders.map(\.name), ["Alpha", "mid", "zeta"])
        let files = [make("b.txt", dir: false), make("A.txt", dir: false), make("c.txt", dir: false)]
            .sorted { FileTreeViewModel.compare($0, $1) }
        XCTAssertEqual(files.map(\.name), ["A.txt", "b.txt", "c.txt"])
    }

    @MainActor
    func testWindowFilePickerListsFoldersFirstThenFiles() async {
        let engine = FakeSFTEngine()
        engine.listing["/root"] = [entry("b.txt"), entry("Zeta", dir: true),
                                   entry("a.txt"), entry("Alpha", dir: true)]
        let model = WindowFilePickerModel(engine: engine, root: "/root")
        model.loadCurrent()
        await waitUntil { !model.isLoading }
        XCTAssertEqual(model.folders.map(\.name), ["Alpha", "Zeta"])
        XCTAssertEqual(model.files.map(\.name), ["a.txt", "b.txt"])
    }

    // MARK: Operations

    @MainActor
    func testCreateFileWritesIntoParentAndRefreshesRows() async {
        let engine = FakeSFTEngine()
        engine.listing["/root"] = [entry("a.txt")]
        let vm = FileTreeViewModel(engine: engine, root: "/root")
        vm.loadRoot()
        await waitUntil { !vm.isRootLoading }

        try? await vm.createFile(in: "/root", named: "new.txt")
        XCTAssertEqual(engine.createdFiles, ["/root/new.txt"])
        // The row list reflects the re-listed directory (fake returns the
        // original listing, so the row count is unchanged — the engine call
        // and the refresh are what is under test).
        XCTAssertFalse(vm.rows.isEmpty)
    }

    @MainActor
    func testCreateDirectoryUsesMkdirPath() async {
        let engine = FakeSFTEngine()
        engine.listing["/root"] = []
        let vm = FileTreeViewModel(engine: engine, root: "/root")
        vm.loadRoot()
        await waitUntil { !vm.isRootLoading }

        try? await vm.createDirectory(in: "/root", named: "sub")
        XCTAssertEqual(engine.createdDirectories, ["/root/sub"])
    }

    @MainActor
    func testRenameStaysInTheSameDirectory() async {
        let engine = FakeSFTEngine()
        engine.listing["/root"] = [entry("old.txt")]
        let vm = FileTreeViewModel(engine: engine, root: "/root")
        vm.loadRoot()
        await waitUntil { !vm.isRootLoading }

        let file = RemoteFile(path: "/root/old.txt", name: "old.txt",
                              isDirectory: false, size: 4, mtime: nil, permissions: "")
        try? await vm.rename(file, to: "new.txt")
        XCTAssertEqual(engine.renames.count, 1)
        XCTAssertEqual(engine.renames.first?.old, "/root/old.txt")
        XCTAssertEqual(engine.renames.first?.new, "/root/new.txt")
    }

    @MainActor
    func testDeleteRemovesPathAndDropsExpansionForFolders() async {
        let engine = FakeSFTEngine()
        engine.listing["/root"] = [entry("gone.txt")]
        let vm = FileTreeViewModel(engine: engine, root: "/root")
        vm.loadRoot()
        await waitUntil { !vm.isRootLoading }

        let file = RemoteFile(path: "/root/gone.txt", name: "gone.txt",
                              isDirectory: false, size: 4, mtime: nil, permissions: "")
        try? await vm.delete(file)
        XCTAssertEqual(engine.removed, ["/root/gone.txt"])
    }

    @MainActor
    func testDeleteFolderClearsItsExpansion() async {
        let engine = FakeSFTEngine()
        engine.listing["/root"] = [entry("sub", dir: true)]
        engine.listing["/root/sub"] = [entry("inner.txt")]
        let vm = FileTreeViewModel(engine: engine, root: "/root")
        vm.loadRoot()
        await waitUntil { !vm.isRootLoading }

        let folder = RemoteFile(path: "/root/sub", name: "sub",
                                isDirectory: true, size: nil, mtime: nil, permissions: "")
        vm.toggle(folder)
        await waitUntil { vm.rows.contains { row in
            if case .node(let f) = row.content { return f.path == "/root/sub/inner.txt" }
            return false
        } }

        try? await vm.delete(folder)
        XCTAssertEqual(engine.removed, ["/root/sub"])
        XCTAssertFalse(vm.expandedPaths.contains("/root/sub"))
    }

    // MARK: Large-directory performance (todo: 大目錄效能 — 100+ 不卡、懶載入、不整樹載入)

    @MainActor
    func testRootLoadListsOnlyRootNotWholeTree() async {
        let engine = FakeSFTEngine()
        var rootEntries: [RemoteEntry] = []
        for i in 0..<150 { rootEntries.append(entry("file\(i).txt")) }
        rootEntries.append(entry("subA", dir: true))
        rootEntries.append(entry("subB", dir: true))
        engine.listing["/root"] = rootEntries
        var subA: [RemoteEntry] = []
        for i in 0..<150 { subA.append(entry("inner\(i).txt")) }
        engine.listing["/root/subA"] = subA

        let vm = FileTreeViewModel(engine: engine, root: "/root")
        vm.loadRoot()
        await waitUntil { !vm.isRootLoading }

        // 150 files + 2 folders = 152 rows.
        XCTAssertEqual(vm.rows.count, 152)
        // Only the root was listed — subfolders were NOT loaded (no whole-tree load).
        XCTAssertEqual(engine.listedPaths, ["/root"])
    }

    @MainActor
    func testExpandLoadsOnlyThatSubfolder() async {
        let engine = FakeSFTEngine()
        var rootEntries: [RemoteEntry] = []
        for i in 0..<120 { rootEntries.append(entry("file\(i).txt")) }
        rootEntries.append(entry("subA", dir: true))
        rootEntries.append(entry("subB", dir: true))
        engine.listing["/root"] = rootEntries
        var subA: [RemoteEntry] = []
        for i in 0..<120 { subA.append(entry("inner\(i).txt")) }
        engine.listing["/root/subA"] = subA
        engine.listing["/root/subB"] = [entry("only.txt")]

        let vm = FileTreeViewModel(engine: engine, root: "/root")
        vm.loadRoot()
        await waitUntil { !vm.isRootLoading }

        guard let subAFile = nodeFiles(vm.rows).first(where: { $0.path == "/root/subA" }) else {
            return XCTFail("subA row missing")
        }
        vm.toggle(subAFile)
        await waitUntil { vm.rows.contains { row in
            if case .node(let f) = row.content { return f.path == "/root/subA/inner0.txt" }
            return false
        } }

        // Only root + the expanded subA were listed; unexpanded subB was not.
        XCTAssertEqual(Set(engine.listedPaths), ["/root", "/root/subA"])
        // 120 root files + subA + subB + 120 subA files = 242 rows.
        XCTAssertEqual(vm.rows.count, 242)
    }

    @MainActor
    func testCollapseAndReexpandIsCachedNoRelist() async {
        let engine = FakeSFTEngine()
        engine.listing["/root"] = [entry("sub", dir: true)]
        var sub: [RemoteEntry] = []
        for i in 0..<100 { sub.append(entry("f\(i).txt")) }
        engine.listing["/root/sub"] = sub

        let vm = FileTreeViewModel(engine: engine, root: "/root")
        vm.loadRoot()
        await waitUntil { !vm.isRootLoading }

        guard let subFile = nodeFiles(vm.rows).first(where: { $0.path == "/root/sub" }) else {
            return XCTFail("sub row missing")
        }

        vm.toggle(subFile)  // expand
        await waitUntil { vm.rows.count == 101 }  // 1 folder + 100 files
        vm.toggle(subFile)  // collapse
        await waitUntil { vm.rows.count == 1 }
        vm.toggle(subFile)  // re-expand — cached, must NOT re-list
        await waitUntil { vm.rows.count == 101 }

        // /root/sub was listed exactly once (cache honored on re-expand).
        XCTAssertEqual(engine.listedPaths.filter { $0 == "/root/sub" }.count, 1)
    }

    // MARK: Error handling (todo: 錯誤處理 — 權限不足、目錄不存在、SFTP 斷線)

    func testChineseErrorClassifiesPermissionDenied() {
        let err = SFTPStatusError(code: .permissionDenied, message: "no")
        XCTAssertTrue(FileTreeViewModel.chineseError(err).contains("權限不足"))
    }

    func testChineseErrorClassifiesDirectoryNotFound() {
        let err = SFTPStatusError(code: .noSuchFile, message: "no")
        XCTAssertTrue(FileTreeViewModel.chineseError(err).contains("不存在"))
    }

    func testChineseErrorClassifiesSFTPDropped() {
        XCTAssertTrue(FileTreeViewModel.chineseError(SFTPClient.SFTPClientError.notConnected).contains("斷開"))
        XCTAssertTrue(FileTreeViewModel.chineseError(SFTPClient.SFTPClientError.channelClosed).contains("斷開"))
    }

    @MainActor
    func testRootLoadPermissionDeniedShowsChinesePrompt() async {
        let engine = FakeSFTEngine()
        engine.listErrors["/root"] = SFTPStatusError(code: .permissionDenied, message: "no")
        let vm = FileTreeViewModel(engine: engine, root: "/root")
        vm.loadRoot()
        await waitUntil { vm.rootError != nil }
        XCTAssertTrue(vm.rootError?.contains("權限不足") == true)
    }

    @MainActor
    func testSubfolderLoadFailureShowsErrorRowAndRefreshRecovers() async {
        let engine = FakeSFTEngine()
        engine.listing["/root"] = [entry("sub", dir: true)]
        engine.listing["/root/sub"] = [entry("inner.txt")]
        engine.listErrors["/root/sub"] = SFTPStatusError(code: .permissionDenied, message: "no")
        let vm = FileTreeViewModel(engine: engine, root: "/root")
        vm.loadRoot()
        await waitUntil { !vm.isRootLoading }

        guard let sub = nodeFiles(vm.rows).first(where: { $0.path == "/root/sub" }) else {
            return XCTFail("sub row missing")
        }
        vm.toggle(sub)
        // The failed sub-directory stays expanded and shows an inline error row.
        await waitUntil { vm.rows.contains { row in
            if case .error = row.content { return true }
            return false
        } }
        XCTAssertTrue(vm.loadErrors["/root/sub"]?.contains("權限不足") == true)

        // The permission is fixed; the error row's refresh re-lists the folder.
        engine.listErrors["/root/sub"] = nil
        vm.reload(path: "/root/sub")
        await waitUntil { vm.rows.contains { row in
            if case .node(let f) = row.content { return f.path == "/root/sub/inner.txt" }
            return false
        } }
        XCTAssertFalse(vm.loadErrors["/root/sub"] != nil)
    }

    // MARK: Acceptance (todo: 驗收 — 開大型專案目錄流暢、新增/改名/刪除後列表即時更新、中文檔名正常)

    /// 新增檔案後，重新列出的列表立刻出現新檔案（列表即時更新）。
    @MainActor
    func testCreateFileImmediatelyAddsRow() async {
        let engine = FakeSFTEngine()
        engine.listing["/root"] = [entry("a.txt")]
        let vm = FileTreeViewModel(engine: engine, root: "/root")
        vm.loadRoot()
        await waitUntil { !vm.isRootLoading }
        XCTAssertFalse(nodeFiles(vm.rows).contains { $0.name == "新檔案.txt" })

        try? await vm.createFile(in: "/root", named: "新檔案.txt")
        await waitUntil { nodeFiles(vm.rows).contains { $0.name == "新檔案.txt" } }
        XCTAssertTrue(nodeFiles(vm.rows).contains { $0.name == "新檔案.txt" })
    }

    /// 新增資料夾後，列表立刻出現該資料夾。
    @MainActor
    func testCreateDirectoryImmediatelyAddsRow() async {
        let engine = FakeSFTEngine()
        engine.listing["/root"] = []
        let vm = FileTreeViewModel(engine: engine, root: "/root")
        vm.loadRoot()
        await waitUntil { !vm.isRootLoading }

        try? await vm.createDirectory(in: "/root", named: "新資料夾")
        await waitUntil { nodeFiles(vm.rows).contains { $0.name == "新資料夾" && $0.isDirectory } }
        XCTAssertTrue(nodeFiles(vm.rows).contains { $0.name == "新資料夾" && $0.isDirectory })
    }

    /// 改名後，舊名稱消失、新名稱出現（列表即時更新）。
    @MainActor
    func testRenameImmediatelyUpdatesRows() async {
        let engine = FakeSFTEngine()
        engine.listing["/root"] = [entry("舊名稱.txt")]
        let vm = FileTreeViewModel(engine: engine, root: "/root")
        vm.loadRoot()
        await waitUntil { !vm.isRootLoading }

        guard let file = nodeFiles(vm.rows).first(where: { $0.name == "舊名稱.txt" }) else {
            return XCTFail("old row missing")
        }
        try? await vm.rename(file, to: "新名稱.txt")
        await waitUntil { nodeFiles(vm.rows).contains { $0.name == "新名稱.txt" } }
        XCTAssertTrue(nodeFiles(vm.rows).contains { $0.name == "新名稱.txt" })
        XCTAssertFalse(nodeFiles(vm.rows).contains { $0.name == "舊名稱.txt" })
    }

    /// 刪除後，該列立刻從列表消失（列表即時更新）。
    @MainActor
    func testDeleteImmediatelyRemovesRow() async {
        let engine = FakeSFTEngine()
        engine.listing["/root"] = [entry("a.txt"), entry("要刪掉的.txt")]
        let vm = FileTreeViewModel(engine: engine, root: "/root")
        vm.loadRoot()
        await waitUntil { !vm.isRootLoading }

        guard let file = nodeFiles(vm.rows).first(where: { $0.name == "要刪掉的.txt" }) else {
            return XCTFail("row missing")
        }
        try? await vm.delete(file)
        await waitUntil { !nodeFiles(vm.rows).contains { $0.name == "要刪掉的.txt" } }
        XCTAssertFalse(nodeFiles(vm.rows).contains { $0.name == "要刪掉的.txt" })
        XCTAssertTrue(nodeFiles(vm.rows).contains { $0.name == "a.txt" })
    }

    /// 中文檔名：建立、列目錄、排序都能正確處理中文（不亂碼、不丟字）。
    @MainActor
    func testChineseFilenamesCreateListAndSort() async {
        let engine = FakeSFTEngine()
        engine.listing["/root"] = [entry("乙.txt"), entry("甲.txt"), entry("丙.txt")]
        let vm = FileTreeViewModel(engine: engine, root: "/root")
        vm.loadRoot()
        await waitUntil { !vm.isRootLoading }

        // 中文名稱完整保留。
        let names = nodeFiles(vm.rows).map(\.name)
        XCTAssertEqual(Set(names), Set(["甲.txt", "乙.txt", "丙.txt"]))

        // 新增中文檔名後，列表出現且名稱正確。
        try? await vm.createFile(in: "/root", named: "丁.txt")
        await waitUntil { nodeFiles(vm.rows).contains { $0.name == "丁.txt" } }
        XCTAssertTrue(nodeFiles(vm.rows).contains { $0.name == "丁.txt" })

        // 改名成中文，舊名消失、新名出現。
        guard let yi = nodeFiles(vm.rows).first(where: { $0.name == "乙.txt" }) else {
            return XCTFail("乙.txt missing")
        }
        try? await vm.rename(yi, to: "乙改名.txt")
        await waitUntil { nodeFiles(vm.rows).contains { $0.name == "乙改名.txt" } }
        XCTAssertTrue(nodeFiles(vm.rows).contains { $0.name == "乙改名.txt" })
        XCTAssertFalse(nodeFiles(vm.rows).contains { $0.name == "乙.txt" })
    }

    /// 中文檔名排序：資料夾一律排在檔案前面，中文名稱完整保留（不亂碼、不丟字）。
    /// 同組內中文名的相對順序取決於 locale 的 collation，故只驗結構性性質。
    func testChineseFilenamesSortFoldersFirst() {
        func make(_ n: String, dir: Bool) -> RemoteFile {
            RemoteFile(path: "/root/\(n)", name: n, isDirectory: dir,
                       size: dir ? nil : 4, mtime: nil, permissions: "")
        }
        let mixed: [RemoteFile] = [
            make("資料夾丙", dir: true), make("甲.txt", dir: false),
            make("資料夾甲", dir: true), make("乙.txt", dir: false)
        ]
        let sorted = mixed.sorted { FileTreeViewModel.compare($0, $1) }
        // Folders always come before files.
        XCTAssertTrue(sorted[0].isDirectory && sorted[1].isDirectory)
        XCTAssertFalse(sorted[2].isDirectory)
        XCTAssertFalse(sorted[3].isDirectory)
        // Chinese names are preserved intact in each group.
        XCTAssertEqual(Set(sorted.prefix(2).map(\.name)), Set(["資料夾甲", "資料夾丙"]))
        XCTAssertEqual(Set(sorted.suffix(2).map(\.name)), Set(["甲.txt", "乙.txt"]))
    }

    private func waitUntil(_ condition: @MainActor () -> Bool, timeout: TimeInterval = 2) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }
}
