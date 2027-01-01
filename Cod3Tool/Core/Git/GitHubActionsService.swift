// GitHubActionsService.swift
// GitHub Actions (todo Phase 7, Butter 2027-01-02 Client ID provided):
// list workflow runs, trigger workflow_dispatch, view log, cancel run —
// all through the GitHub REST API with the device-flow token from
// Keychain. Scope decided earlier: status + log only, no step detail,
// no artifact download.

import Foundation

public struct GitHubWorkflow: Decodable, Identifiable, Equatable, Sendable {
    public let id: Int
    public let name: String
    public let path: String
    public let state: String
}

public struct GitHubWorkflowsResponse: Decodable, Sendable {
    public let totalCount: Int
    public let workflows: [GitHubWorkflow]
    enum CodingKeys: String, CodingKey {
        case totalCount = "total_count"
        case workflows
    }
}

public struct GitHubJob: Decodable, Identifiable, Equatable, Sendable {
    public let id: Int
    public let name: String
    public let status: String
    public let conclusion: String?
}

public struct GitHubJobsResponse: Decodable, Sendable {
    public let totalCount: Int
    public let jobs: [GitHubJob]
    enum CodingKeys: String, CodingKey {
        case totalCount = "total_count"
        case jobs
    }
}

public enum GitHubActionsError: LocalizedError, Equatable {
    case notSignedIn
    case notGitHubRepo
    case api(String)

    public var errorDescription: String? {
        switch self {
        case .notSignedIn:
            return "尚未登入 GitHub，請先在「設定」用裝置碼登入"
        case .notGitHubRepo:
            return "這個 repo 的 origin 不是 GitHub，無法看 Actions"
        case .api(let message):
            return message
        }
    }
}

public final class GitHubActionsService: @unchecked Sendable {
    public typealias TokenProvider = @Sendable () -> String?
    /// Injectable transport for tests: returns (data, statusCode).
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, Int)

    private let tokenProvider: TokenProvider
    private let transport: Transport

    public init(tokenProvider: @escaping TokenProvider,
                transport: Transport? = nil) {
        self.tokenProvider = tokenProvider
        self.transport = transport ?? { request in
            let (data, response) = try await URLSession.shared.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        }
    }

    /// Parse owner/repo from a git remote URL (https or ssh form).
    public static func ownerRepo(fromRemoteURL url: String) -> (owner: String, repo: String)? {
        var text = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasSuffix(".git") { text = String(text.dropLast(4)) }
        // git@github.com:owner/repo  |  ssh://git@github.com/owner/repo
        // https://github.com/owner/repo
        guard let range = text.range(of: "github.com") else { return nil }
        var rest = String(text[range.upperBound...])
        if rest.hasPrefix(":") || rest.hasPrefix("/") { rest = String(rest.dropFirst()) }
        let parts = rest.split(separator: "/").map(String.init)
        guard parts.count >= 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return (parts[0], parts[1])
    }

    public func listRuns(owner: String, repo: String) async throws -> [GitHubWorkflowRun] {
        let data = try await request(
            path: "/repos/\(owner)/\(repo)/actions/runs?per_page=20")
        return try JSONDecoder().decode(GitHubWorkflowRunsResponse.self, from: data).workflowRuns
    }

    public func listWorkflows(owner: String, repo: String) async throws -> [GitHubWorkflow] {
        let data = try await request(path: "/repos/\(owner)/\(repo)/actions/workflows")
        return try JSONDecoder().decode(GitHubWorkflowsResponse.self, from: data).workflows
            .filter { $0.state == "active" }
    }

    /// Trigger workflow_dispatch on a branch (default: current branch).
    public func dispatch(owner: String, repo: String, workflowID: Int, ref: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["ref": ref])
        _ = try await request(
            path: "/repos/\(owner)/\(repo)/actions/workflows/\(workflowID)/dispatches",
            method: "POST", body: body)
    }

    public func cancel(owner: String, repo: String, runID: Int) async throws {
        _ = try await request(
            path: "/repos/\(owner)/\(repo)/actions/runs/\(runID)/cancel",
            method: "POST")
    }

    /// Plain-text log: jobs of the run, then each job's log endpoint
    /// (the run-level logs endpoint returns a zip; job logs are text).
    public func log(owner: String, repo: String, runID: Int) async throws -> String {
        let jobsData = try await request(
            path: "/repos/\(owner)/\(repo)/actions/runs/\(runID)/jobs")
        let jobs = try JSONDecoder().decode(GitHubJobsResponse.self, from: jobsData).jobs
        guard !jobs.isEmpty else { return "這個 run 還沒有 job log。" }
        var sections: [String] = []
        for job in jobs.prefix(5) {
            let data = try await request(
                path: "/repos/\(owner)/\(repo)/actions/jobs/\(job.id)/logs",
                accept: "text/plain")
            let text = String(decoding: data, as: UTF8.self)
            // Keep the tail: failures are at the end, and logs can be huge.
            let tail = text.count > 20000 ? String(text.suffix(20000)) : text
            sections.append("=== \(job.name)（\(job.conclusion ?? job.status)）===\n\(tail)")
        }
        return sections.joined(separator: "\n\n")
    }

    private func request(path: String, method: String = "GET",
                         body: Data? = nil,
                         accept: String = "application/vnd.github+json") async throws -> Data {
        guard let token = tokenProvider(), !token.isEmpty else {
            throw GitHubActionsError.notSignedIn
        }
        var request = URLRequest(url: URL(string: "https://api.github.com" + path)!)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        if body != nil {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, status) = try await transport(request)
        guard (200..<300).contains(status) else {
            throw GitHubActionsError.api(Self.chineseMessage(status: status, data: data))
        }
        return data
    }

    public static func chineseMessage(status: Int, data: Data) -> String {
        switch status {
        case 401:
            return "GitHub 登入已失效，請在「設定」重新登入"
        case 403:
            return "GitHub 拒絕這個操作（權限不足或觸發 rate limit），稍後再試"
        case 404:
            return "找不到這個 repo 或 workflow，確認 origin 是 GitHub 且登入帳號有權限"
        case 422:
            return "GitHub 無法執行（workflow 可能沒有 workflow_dispatch，或分支不存在）"
        default:
            let message = (try? JSONSerialization.jsonObject(with: data))
                .flatMap { ($0 as? [String: Any])?["message"] as? String }
            return "GitHub API 錯誤（\(status)）\(message.map { "：\($0)" } ?? "")"
        }
    }
}
