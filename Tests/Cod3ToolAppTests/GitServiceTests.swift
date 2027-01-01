// GitServiceTests.swift
// Phase 7 unit tests (todo: 單元測試 分支/狀態解析、Actions API 回應解析).

import XCTest
@testable import Cod3ToolApp

final class GitServiceTests: XCTestCase {

    // MARK: Status parsing

    func testParseStatusBranchAheadBehindAndChanges() {
        let output = """
        ## master...origin/master [ahead 2, behind 1]
         M Cod3Tool/App.swift
        M  staged.txt
        ?? new file.txt
        """
        let status = GitService.parseStatus(output)
        XCTAssertEqual(status.branch, "master")
        XCTAssertEqual(status.upstream, "origin/master")
        XCTAssertEqual(status.ahead, 2)
        XCTAssertEqual(status.behind, 1)
        XCTAssertEqual(status.changedCount, 3)
        XCTAssertEqual(status.changes[0].path, "Cod3Tool/App.swift")
        XCTAssertEqual(status.changes[0].statusLabel, "修改")
        XCTAssertTrue(status.changes[2].isUntracked)
        XCTAssertEqual(status.changes[2].path, "new file.txt")
    }

    func testParseStatusCleanDetachedAndNoCommits() {
        let clean = GitService.parseStatus("## main...origin/main\n")
        XCTAssertTrue(clean.isClean)
        XCTAssertEqual(clean.branch, "main")

        let detached = GitService.parseStatus("## HEAD (no branch)\n M a.txt\n")
        XCTAssertNil(detached.branch)
        XCTAssertEqual(detached.changedCount, 1)

        let fresh = GitService.parseStatus("## No commits yet on master\n?? a.txt\n")
        XCTAssertEqual(fresh.branch, "master")
    }

    func testParseStatusRenameAndConflict() {
        let output = """
        ## master
        R  old.txt -> new.txt
        UU both.txt
        """
        let status = GitService.parseStatus(output)
        XCTAssertEqual(status.changes[0].path, "new.txt")
        XCTAssertEqual(status.changes[0].originalPath, "old.txt")
        XCTAssertEqual(status.changes[0].statusLabel, "改名")
        XCTAssertTrue(status.changes[1].isConflicted)
        XCTAssertEqual(status.changes[1].statusLabel, "衝突")
    }

    func testParseBranches() {
        let branches = GitService.parseBranches("*\tmaster\n \tfeature/git\n \tdev\n")
        XCTAssertEqual(branches.count, 3)
        XCTAssertEqual(branches[0].name, "master")
        XCTAssertTrue(branches[0].isCurrent)
        XCTAssertFalse(branches[1].isCurrent)
    }

    // MARK: Actions API parsing

    func testParseWorkflowRuns() throws {
        let json = """
        {"total_count":2,"workflow_runs":[
          {"id":1,"name":"ios","status":"completed","conclusion":"success",
           "head_branch":"master","html_url":"https://example.com/1",
           "created_at":"2027-01-01T00:00:00Z"},
          {"id":2,"name":"spm","status":"in_progress","conclusion":null,
           "head_branch":"master","html_url":"https://example.com/2",
           "created_at":"2027-01-01T01:00:00Z"}
        ]}
        """
        let runs = try GitService.parseWorkflowRuns(Data(json.utf8))
        XCTAssertEqual(runs.count, 2)
        XCTAssertEqual(runs[0].statusLabel, "成功")
        XCTAssertEqual(runs[1].statusLabel, "進行中")
        XCTAssertEqual(runs[0].headBranch, "master")
    }

    // MARK: Command encoding

    func testEncodeArgIsShellSafe() {
        // Spaces, quotes and Chinese survive as base64url only.
        let encoded = GitService.encodeArg("fix: 修好 \"引號\" 與 空格")
        XCTAssertFalse(encoded.contains(" "))
        XCTAssertFalse(encoded.contains("\""))
        XCTAssertFalse(encoded.contains("+"))
        XCTAssertFalse(encoded.contains("/"))
        XCTAssertFalse(encoded.contains("="))
        XCTAssertTrue(GitService.command(for: ["status"]).hasPrefix("cod3git "))
    }

    // MARK: Sync outcome messages

    func testSyncOutcomeMessages() {
        let rejected = GitService.syncOutcome(
            operation: "push",
            result: GitCommandResult(
                exitCode: 1, stdout: "",
                stderr: "! [rejected] master -> master (non-fast-forward)"))
        XCTAssertFalse(rejected.succeeded)
        XCTAssertTrue(rejected.message.contains("先 pull"))

        let conflict = GitService.syncOutcome(
            operation: "pull",
            result: GitCommandResult(
                exitCode: 1, stdout: "CONFLICT (content): Merge conflict in a.txt",
                stderr: "Automatic merge failed"))
        XCTAssertTrue(conflict.message.contains("衝突"))

        let upToDate = GitService.syncOutcome(
            operation: "push",
            result: GitCommandResult(
                exitCode: 0, stdout: "", stderr: "Everything up-to-date"))
        XCTAssertTrue(upToDate.succeeded)

        let auth = GitService.syncOutcome(
            operation: "push",
            result: GitCommandResult(
                exitCode: 128, stdout: "",
                stderr: "fatal: Authentication failed for 'https://github.com/x/y'"))
        XCTAssertTrue(auth.message.contains("憑證"))
    }

    // MARK: Service behavior with fake exec

    func testSwitchBranchBlockedWhenDirty() async {
        let service = GitService(exec: { _ in
            GitCommandResult(
                exitCode: 0,
                stdout: "## master\n M a.txt\n",
                stderr: "")
        })
        do {
            try await service.switchBranch("dev")
            XCTFail("dirty worktree must block branch switch")
        } catch let error as GitError {
            XCTAssertEqual(error, .dirtyWorktree(count: 1))
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    func testStatusNilWhenNotRepository() async throws {
        let service = GitService(exec: { _ in
            GitCommandResult(
                exitCode: 128, stdout: "",
                stderr: "fatal: not a git repository (or any of the parent directories): .git")
        })
        let status = try await service.status()
        XCTAssertNil(status)
    }

    func testCommitRequiresSelectionAndMessage() async {
        let service = GitService(exec: { _ in
            GitCommandResult(exitCode: 0, stdout: "", stderr: "")
        })
        do {
            try await service.commit(paths: [], message: "x")
            XCTFail("empty selection must throw")
        } catch let error as GitError {
            XCTAssertEqual(error, .emptySelection)
        } catch { XCTFail("unexpected: \(error)") }

        do {
            try await service.commit(paths: ["a.txt"], message: "  ")
            XCTFail("empty message must throw")
        } catch let error as GitError {
            XCTAssertEqual(error, .emptyMessage)
        } catch { XCTFail("unexpected: \(error)") }
    }
}
