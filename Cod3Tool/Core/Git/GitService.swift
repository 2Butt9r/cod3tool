// GitService.swift
// Phase 7 Git (todo: GitService 主機端). All git work runs the host's
// git CLI through the SSH exec channel (DECISIONS.md section 16: no
// separate RPC, no reimplemented Git protocol).
//
// The exec command is `cod3git <base64url-arg>...`: the desktop agent
// intercepts it (same pattern as `cod3search`) and runs git with an
// argument list, so file paths and commit messages never pass through
// a Windows shell and need no quoting. The agent allowlists the git
// subcommands this service uses.

import Foundation
import Cod3ToolSSH

// MARK: - Models

/// One changed file from `git status --porcelain=v1`.
public struct GitFileChange: Identifiable, Equatable, Sendable {
    /// Path relative to the repo root (the new path for renames).
    public let path: String
    /// Original path for renames/copies, otherwise nil.
    public let originalPath: String?
    /// Index (staged) status letter, " " when unchanged, "?" untracked.
    public let indexStatus: String
    /// Worktree status letter, " " when unchanged, "?" untracked.
    public let worktreeStatus: String

    public var id: String { path }
    public var isUntracked: Bool { indexStatus == "?" }
    public var isConflicted: Bool {
        indexStatus == "U" || worktreeStatus == "U"
            || (indexStatus == "A" && worktreeStatus == "A")
            || (indexStatus == "D" && worktreeStatus == "D")
    }

    /// Short Chinese label for the change kind.
    public var statusLabel: String {
        if isConflicted { return "衝突" }
        if isUntracked { return "新增（未追蹤）" }
        if originalPath != nil { return "改名" }
        let letters = indexStatus + worktreeStatus
        if letters.contains("A") { return "新增" }
        if letters.contains("D") { return "刪除" }
        if letters.contains("M") { return "修改" }
        if letters.contains("R") { return "改名" }
        if letters.contains("C") { return "複製" }
        return "變更"
    }
}

/// Parsed `git status --porcelain=v1 -b` output.
public struct GitStatus: Equatable, Sendable {
    /// Current branch name, nil when detached HEAD.
    public let branch: String?
    public let upstream: String?
    public let ahead: Int
    public let behind: Int
    public let changes: [GitFileChange]

    public var isClean: Bool { changes.isEmpty }
    public var changedCount: Int { changes.count }
}

/// One local branch.
public struct GitBranch: Identifiable, Equatable, Sendable {
    public let name: String
    public let isCurrent: Bool
    public var id: String { name }
}

// MARK: - GitHub Actions models (parsing only; login method undecided)

/// One workflow run from the GitHub REST API
/// (GET /repos/{owner}/{repo}/actions/runs). Decoding only for now:
/// actually calling the API needs the GitHub login Butter has not
/// decided yet (todo Phase 7 first item), so nothing here invents a
/// token or OAuth flow.
public struct GitHubWorkflowRun: Decodable, Identifiable, Equatable, Sendable {
    public let id: Int
    public let name: String?
    /// queued / in_progress / completed ...
    public let status: String
    /// success / failure / cancelled / nil while running.
    public let conclusion: String?
    public let headBranch: String?
    public let htmlURL: String?
    public let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id, name, status, conclusion
        case headBranch = "head_branch"
        case htmlURL = "html_url"
        case createdAt = "created_at"
    }

    /// Chinese status label: 成功 / 失敗 / 進行中 / 已取消 / 等待中.
    public var statusLabel: String {
        switch (status, conclusion) {
        case ("completed", "success"): return "成功"
        case ("completed", "failure"): return "失敗"
        case ("completed", "cancelled"): return "已取消"
        case ("completed", let other?): return other
        case ("in_progress", _): return "進行中"
        case ("queued", _), ("waiting", _), ("requested", _): return "等待中"
        default: return status
        }
    }
}

public struct GitHubWorkflowRunsResponse: Decodable, Sendable {
    public let totalCount: Int
    public let workflowRuns: [GitHubWorkflowRun]

    enum CodingKeys: String, CodingKey {
        case totalCount = "total_count"
        case workflowRuns = "workflow_runs"
    }
}

// MARK: - Errors and results

public enum GitError: LocalizedError, Equatable {
    case notRepository
    /// Branch switch blocked: uncommitted changes must be committed
    /// first (todo Phase 7 GitService rule).
    case dirtyWorktree(count: Int)
    case emptySelection
    case emptyMessage
    case commandFailed(message: String)

    public var errorDescription: String? {
        switch self {
        case .notRepository:
            return "這個資料夾不是 git repo"
        case .dirtyWorktree(let count):
            return "還有 \(count) 個未 commit 的變更，請先 commit 再切換分支"
        case .emptySelection:
            return "請先勾選要 commit 的檔案"
        case .emptyMessage:
            return "請先輸入 commit 訊息"
        case .commandFailed(let message):
            return message
        }
    }
}

/// Raw result of one remote git invocation.
public struct GitCommandResult: Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public init(exitCode: Int32, stdout: String, stderr: String) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

/// Outcome of push / pull / fetch with a clear Chinese explanation
/// (todo: push / pull 成功、衝突、需要先 pull 顯示清楚中文原因).
public struct GitSyncOutcome: Equatable, Sendable {
    public let succeeded: Bool
    public let message: String
}

// MARK: - Service

public final class GitService: @unchecked Sendable {
    /// Runs one exec command string on the host and collects output.
    public typealias Exec = @Sendable (String) async throws -> GitCommandResult

    private let exec: Exec

    public init(exec: @escaping Exec) {
        self.exec = exec
    }

    /// Bridge the streaming SSH exec channel into a collecting call.
    public convenience init(service: SSHSessionService) {
        self.init(exec: { command in
            try await withCheckedThrowingContinuation { continuation in
                let box = ExecCollectBox(continuation: continuation)
                Task {
                    do {
                        _ = try await service.exec(command) { kind, data in
                            box.append(kind: kind, data: data)
                        } onExit: { code in
                            box.finish(exitCode: code)
                        }
                    } catch {
                        box.fail(error)
                    }
                }
            }
        })
    }

    // MARK: Command encoding

    /// base64url without padding, so args survive any shell untouched.
    public static func encodeArg(_ arg: String) -> String {
        Data(arg.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func command(for args: [String]) -> String {
        "cod3git " + args.map(encodeArg).joined(separator: " ")
    }

    @discardableResult
    public func run(_ args: [String]) async throws -> GitCommandResult {
        try await exec(Self.command(for: args))
    }

    // MARK: Status / branches

    /// Current repo status, or nil when the workspace is not a git repo.
    public func status() async throws -> GitStatus? {
        let result = try await run(["status", "--porcelain=v1", "-b"])
        if result.exitCode != 0 {
            if Self.isNotRepository(result) { return nil }
            throw GitError.commandFailed(message: Self.firstLine(result.stderr)
                ?? "git status 失敗（exit \(result.exitCode)）")
        }
        return Self.parseStatus(result.stdout)
    }

    /// origin remote URL (for GitHub Actions owner/repo parsing).
    public func remoteURL() async throws -> String? {
        let result = try await run(["remote", "get-url", "origin"])
        guard result.exitCode == 0 else { return nil }
        let url = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return url.isEmpty ? nil : url
    }

    public func branches() async throws -> [GitBranch] {
        let result = try await run([
            "for-each-ref", "--format=%(HEAD)%09%(refname:short)", "refs/heads",
        ])
        guard result.exitCode == 0 else {
            if Self.isNotRepository(result) { throw GitError.notRepository }
            throw GitError.commandFailed(message: Self.firstLine(result.stderr)
                ?? "讀取分支失敗（exit \(result.exitCode)）")
        }
        return Self.parseBranches(result.stdout)
    }

    // MARK: Commit

    /// Stage exactly the selected paths and commit only those paths.
    /// Nothing is committed that the user did not tick.
    public func commit(paths: [String], message: String) async throws {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !paths.isEmpty else { throw GitError.emptySelection }
        guard !trimmed.isEmpty else { throw GitError.emptyMessage }

        let add = try await run(["add", "--"] + paths)
        guard add.exitCode == 0 else {
            throw GitError.commandFailed(message: Self.firstLine(add.stderr)
                ?? "git add 失敗（exit \(add.exitCode)）")
        }
        let commit = try await run(["commit", "-m", trimmed, "--"] + paths)
        guard commit.exitCode == 0 else {
            let detail = Self.firstLine(commit.stderr) ?? Self.firstLine(commit.stdout)
            throw GitError.commandFailed(message: detail
                ?? "git commit 失敗（exit \(commit.exitCode)）")
        }
    }

    // MARK: Branch switch

    /// Switch branch. Blocked while there are uncommitted changes:
    /// commit first, never carry dirty changes across branches.
    public func switchBranch(_ name: String) async throws {
        guard let status = try await status() else {
            throw GitError.notRepository
        }
        guard status.isClean else {
            throw GitError.dirtyWorktree(count: status.changedCount)
        }
        let result = try await run(["switch", name])
        guard result.exitCode == 0 else {
            throw GitError.commandFailed(message: Self.firstLine(result.stderr)
                ?? "切換分支失敗（exit \(result.exitCode)）")
        }
    }

    // MARK: Push / pull / fetch

    public func push() async throws -> GitSyncOutcome {
        Self.syncOutcome(operation: "push", result: try await run(["push"]))
    }

    public func pull() async throws -> GitSyncOutcome {
        Self.syncOutcome(operation: "pull", result: try await run(["pull"]))
    }

    public func fetch() async throws -> GitSyncOutcome {
        Self.syncOutcome(operation: "fetch", result: try await run(["fetch"]))
    }

    /// Map raw git output to a clear Chinese explanation.
    public static func syncOutcome(
        operation: String,
        result: GitCommandResult
    ) -> GitSyncOutcome {
        let text = (result.stdout + "\n" + result.stderr).lowercased()
        if result.exitCode == 0 {
            if text.contains("everything up-to-date") || text.contains("already up to date") {
                return GitSyncOutcome(succeeded: true, message: "已經是最新，不需要 \(operation)")
            }
            switch operation {
            case "push": return GitSyncOutcome(succeeded: true, message: "push 成功")
            case "pull": return GitSyncOutcome(succeeded: true, message: "pull 成功")
            default: return GitSyncOutcome(succeeded: true, message: "fetch 成功")
            }
        }
        if text.contains("non-fast-forward") || text.contains("fetch first")
            || text.contains("rejected") {
            return GitSyncOutcome(
                succeeded: false,
                message: "遠端有新的 commit，請先 pull 再 push"
            )
        }
        if text.contains("conflict") || text.contains("automatic merge failed") {
            return GitSyncOutcome(
                succeeded: false,
                message: "pull 發生衝突，需要在電腦上處理衝突後再 commit"
            )
        }
        if text.contains("authentication failed") || text.contains("could not read username")
            || text.contains("permission denied") || text.contains("403") {
            return GitSyncOutcome(
                succeeded: false,
                message: "遠端拒絕存取：電腦上的 git 憑證可能已失效，請在電腦上重新登入"
            )
        }
        if text.contains("no upstream") || text.contains("has no upstream branch")
            || text.contains("no tracking information") {
            return GitSyncOutcome(
                succeeded: false,
                message: "這個分支還沒有設定遠端追蹤分支，請先在電腦上 push 一次並設定 upstream"
            )
        }
        if text.contains("could not resolve host") || text.contains("network is unreachable")
            || text.contains("timed out") {
            return GitSyncOutcome(
                succeeded: false,
                message: "連不到遠端，請確認電腦的網路"
            )
        }
        let detail = firstLine(result.stderr) ?? firstLine(result.stdout)
        return GitSyncOutcome(
            succeeded: false,
            message: detail ?? "\(operation) 失敗（exit \(result.exitCode)）"
        )
    }

    // MARK: - Parsing (pure, unit-tested)

    public static func parseStatus(_ output: String) -> GitStatus {
        var branch: String?
        var upstream: String?
        var ahead = 0
        var behind = 0
        var changes: [GitFileChange] = []

        for rawLine in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            if line.hasPrefix("## ") {
                let header = String(line.dropFirst(3))
                if header.hasPrefix("HEAD") {
                    branch = nil
                } else if header.hasPrefix("No commits yet on ") {
                    branch = String(header.dropFirst("No commits yet on ".count))
                } else {
                    // master...origin/master [ahead 1, behind 2]
                    let mainPart = header.split(separator: " ").first.map(String.init) ?? header
                    if let dots = mainPart.range(of: "...") {
                        branch = String(mainPart[..<dots.lowerBound])
                        upstream = String(mainPart[dots.upperBound...])
                    } else {
                        branch = mainPart
                    }
                    ahead = extractCount(header, keyword: "ahead")
                    behind = extractCount(header, keyword: "behind")
                }
                continue
            }
            guard line.count >= 4 else { continue }
            let chars = Array(line)
            let index = String(chars[0])
            let worktree = String(chars[1])
            var pathPart = String(line.dropFirst(3))
            var original: String?
            if let arrow = pathPart.range(of: " -> ") {
                original = unquote(String(pathPart[..<arrow.lowerBound]))
                pathPart = String(pathPart[arrow.upperBound...])
            }
            changes.append(GitFileChange(
                path: unquote(pathPart),
                originalPath: original,
                indexStatus: index,
                worktreeStatus: worktree
            ))
        }
        return GitStatus(
            branch: branch, upstream: upstream,
            ahead: ahead, behind: behind, changes: changes
        )
    }

    public static func parseBranches(_ output: String) -> [GitBranch] {
        output.split(separator: "\n").compactMap { rawLine in
            let line = String(rawLine)
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2 else { return nil }
            let name = String(parts[1]).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return nil }
            return GitBranch(name: name, isCurrent: parts[0].contains("*"))
        }
    }

    public static func parseWorkflowRuns(_ data: Data) throws -> [GitHubWorkflowRun] {
        try JSONDecoder().decode(GitHubWorkflowRunsResponse.self, from: data).workflowRuns
    }

    // MARK: Helpers

    private static func extractCount(_ header: String, keyword: String) -> Int {
        guard let range = header.range(of: keyword + " ") else { return 0 }
        let rest = header[range.upperBound...]
        let digits = rest.prefix { $0.isNumber }
        return Int(digits) ?? 0
    }

    /// Porcelain quotes paths with special characters C-style.
    private static func unquote(_ path: String) -> String {
        var p = path.trimmingCharacters(in: .whitespaces)
        if p.hasPrefix("\"") && p.hasSuffix("\"") && p.count >= 2 {
            p = String(p.dropFirst().dropLast())
            p = p.replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\\\\", with: "\\")
        }
        return p
    }

    private static func isNotRepository(_ result: GitCommandResult) -> Bool {
        result.stderr.lowercased().contains("not a git repository")
    }

    private static func firstLine(_ text: String) -> String? {
        text.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
    }
}

/// Collects streamed exec output and resumes exactly once.
private final class ExecCollectBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stdout = Data()
    private var stderr = Data()
    private var continuation: CheckedContinuation<GitCommandResult, Error>?

    init(continuation: CheckedContinuation<GitCommandResult, Error>) {
        self.continuation = continuation
    }

    func append(kind: SSHChannelDataKind, data: Data) {
        lock.lock()
        switch kind {
        case .stderr: stderr.append(data)
        default: stdout.append(data)
        }
        lock.unlock()
    }

    func finish(exitCode: Int32) {
        lock.lock()
        let cont = continuation
        continuation = nil
        let out = String(decoding: stdout, as: UTF8.self)
        let err = String(decoding: stderr, as: UTF8.self)
        lock.unlock()
        cont?.resume(returning: GitCommandResult(
            exitCode: exitCode, stdout: out, stderr: err
        ))
    }

    func fail(_ error: Error) {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(throwing: error)
    }
}
