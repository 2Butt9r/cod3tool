// Phase8Tests.swift — layout/settings/polish unit tests.

import XCTest
@testable import Cod3ToolApp

@MainActor
final class Phase8Tests: XCTestCase {

    func testTwoWindowTabsAndPortraitMergeOrder() {
        let model = SessionMainWindowModel()
        model.open(path: "/a.swift", name: "a.swift", mode: .editor, in: 1)
        model.open(path: "/b.swift", name: "b.swift", mode: .editor, in: 2)
        model.open(path: "/c.swift", name: "c.swift", mode: .preview, in: 1)
        XCTAssertEqual(model.tabs(in: 1).map(\.name), ["a.swift", "c.swift"])
        XCTAssertEqual(model.tabs(in: 2).map(\.name), ["b.swift"])
        // Portrait merge: main first, then secondary, origins preserved.
        let merged = model.tabs(in: 1) + model.tabs(in: 2)
        XCTAssertEqual(merged.map(\.originWindow), [1, 1, 2])
        XCTAssertEqual(model.activeTab(in: 2)?.name, "b.swift")
    }

    func testSameFileSameModeNoDuplicateSameWindow() {
        let model = SessionMainWindowModel()
        model.open(path: "/a.swift", name: "a.swift", mode: .editor, in: 1)
        model.open(path: "/a.swift", name: "a.swift", mode: .editor, in: 1)
        XCTAssertEqual(model.tabs(in: 1).count, 1)
        model.open(path: "/a.swift", name: "a.swift", mode: .preview, in: 1)
        XCTAssertEqual(model.tabs(in: 1).count, 2)
    }

    func testSecondaryLastTabCloseCollapsesWindow() {
        let model = SessionMainWindowModel()
        model.showSecondWindow = true
        model.openTerminal(in: 2)
        let id = model.tabs(in: 2).first!.id
        model.close(id)
        XCTAssertFalse(model.showSecondWindow)
        XCTAssertTrue(model.tabs(in: 2).isEmpty)
    }

    func testMoveTabAcrossWindowsKeepsIdentity() {
        let model = SessionMainWindowModel()
        model.open(path: "/a.swift", name: "a.swift", mode: .editor, in: 1)
        let id = model.tabs(in: 1).first!.id
        model.move(tabID: id, before: nil, toWindow: 2)
        XCTAssertTrue(model.tabs(in: 1).isEmpty)
        XCTAssertEqual(model.tabs(in: 2).first?.id, id)
        XCTAssertEqual(model.activeTab(in: 2)?.id, id)
    }

    func testEditorFontSettingsRange() {
        XCTAssertEqual(EditorFontSettings.minPercent, 70)
        XCTAssertEqual(EditorFontSettings.maxPercent, 200)
        XCTAssertEqual(EditorFontSettings.increase(100), 110)
        XCTAssertEqual(EditorFontSettings.decrease(70), 70)
        XCTAssertEqual(EditorFontSettings.fontSize(forPercent: 100), 14, accuracy: 0.001)
        XCTAssertEqual(TerminalFontSettings.minPercent, 70)
    }

    func testThemeRoundTrip() {
        AppearanceSettingsStore.save(.dark)
        XCTAssertEqual(AppearanceSettingsStore.load(), .dark)
        AppearanceSettingsStore.save(.system)
        XCTAssertEqual(AppearanceSettingsStore.load(), .system)
    }

    func testMoveCopyDestinationValidation() {
        let dir = RemoteFile(path: "/root/dir", name: "dir", isDirectory: true, size: nil, mtime: nil, permissions: "")
        let file = RemoteFile(path: "/root/a.txt", name: "a.txt", isDirectory: false, size: 1, mtime: nil, permissions: "")
        XCTAssertThrowsError(try FileTreeViewModel.validateDestination(file, dest: "/root"))
        XCTAssertThrowsError(try FileTreeViewModel.validateDestination(dir, dest: "/root/dir/sub"))
        XCTAssertNoThrow(try FileTreeViewModel.validateDestination(file, dest: "/root/dir"))
    }

    func testRecentFilesDedupeAndOrder() {
        RecentFilesStore.add(hostId: "h1", path: "/a.txt", name: "a.txt")
        RecentFilesStore.add(hostId: "h1", path: "/b.txt", name: "b.txt")
        RecentFilesStore.add(hostId: "h1", path: "/a.txt", name: "a.txt")
        let files = RecentFilesStore.files(hostId: "h1")
        XCTAssertEqual(files.first?.path, "/a.txt")
        XCTAssertEqual(files.filter { $0.path == "/a.txt" }.count, 1)
        XCTAssertEqual(RecentFilesStore.recentHostIds().first, "h1")
    }

    func testRecentFileParentPath() {
        XCTAssertEqual(SessionViewModel.parentPath(of: "/root/dir/a.txt"), "/root/dir")
        XCTAssertEqual(SessionViewModel.parentPath(of: "/a.txt"), "/")
        XCTAssertEqual(SessionViewModel.parentPath(of: "a.txt"), "/")
    }

    func testGitHubDeviceFlowConfiguredStartsIdle() {
        // Butter registered the OAuth App 2027-01-02 and provided the
        // Client ID; signed-out state is idle (guidance to sign in).
        XCTAssertTrue(GitHubAuthConfig.isConfigured)
        let flow = GitHubDeviceFlow()
        if case .signedIn = flow.state {
            // A stored token from a previous run is also valid.
        } else {
            XCTAssertEqual(flow.state, .idle)
            XCTAssertNil(flow.token)
        }
    }
}
