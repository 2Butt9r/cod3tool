// GitHubActionsServiceTests.swift
// Actions API (Butter 2027-01-02): remote URL parsing, list/dispatch/
// cancel/log requests with a fake transport, Chinese API errors.

import XCTest
@testable import Cod3ToolApp

final class GitHubActionsServiceTests: XCTestCase {
    func testOwnerRepoParsing() {
        XCTAssertEqual(
            GitHubActionsService.ownerRepo(
                fromRemoteURL: "https://github.com/2Butt9r/cod3tool.git")?.owner,
            "2Butt9r")
        XCTAssertEqual(
            GitHubActionsService.ownerRepo(
                fromRemoteURL: "git@github.com:2Butt9r/cod3tool.git")?.repo,
            "cod3tool")
        XCTAssertEqual(
            GitHubActionsService.ownerRepo(
                fromRemoteURL: "ssh://git@github.com/2Butt9r/cod3tool")?.repo,
            "cod3tool")
        XCTAssertNil(GitHubActionsService.ownerRepo(
            fromRemoteURL: "https://gitlab.com/a/b.git"))
    }

    func testListRunsAndDispatchAndCancel() async throws {
        var requests: [URLRequest] = []
        let service = GitHubActionsService(
            tokenProvider: { "test-token" },
            transport: { request in
                requests.append(request)
                let path = request.url?.path ?? ""
                if path.hasSuffix("/actions/runs") {
                    let json = """
                    {"total_count":1,"workflow_runs":[{"id":42,"name":"ios",\
                    "status":"completed","conclusion":"success",\
                    "head_branch":"master","html_url":"https://example.com",\
                    "created_at":"2027-01-02T00:00:00Z"}]}
                    """
                    return (Data(json.utf8), 200)
                }
                return (Data(), 204)
            })
        let runs = try await service.listRuns(owner: "o", repo: "r")
        XCTAssertEqual(runs.first?.id, 42)
        XCTAssertEqual(runs.first?.statusLabel, "成功")
        try await service.dispatch(owner: "o", repo: "r", workflowID: 7, ref: "master")
        try await service.cancel(owner: "o", repo: "r", runID: 42)
        XCTAssertEqual(requests.count, 3)
        XCTAssertEqual(
            requests[0].value(forHTTPHeaderField: "Authorization"),
            "Bearer test-token")
        XCTAssertTrue(requests[1].url?.path.hasSuffix("/workflows/7/dispatches") ?? false)
        XCTAssertTrue(requests[2].url?.path.hasSuffix("/runs/42/cancel") ?? false)
    }

    func testLogConcatenatesJobLogs() async throws {
        let service = GitHubActionsService(
            tokenProvider: { "t" },
            transport: { request in
                let path = request.url?.path ?? ""
                if path.hasSuffix("/jobs") {
                    let json = """
                    {"total_count":1,"jobs":[{"id":9,"name":"test",\
                    "status":"completed","conclusion":"failure"}]}
                    """
                    return (Data(json.utf8), 200)
                }
                return (Data("error: boom".utf8), 200)
            })
        let log = try await service.log(owner: "o", repo: "r", runID: 42)
        XCTAssertTrue(log.contains("test"))
        XCTAssertTrue(log.contains("error: boom"))
    }

    func testSignedOutAndChineseErrors() async {
        let service = GitHubActionsService(
            tokenProvider: { nil },
            transport: { _ in (Data(), 200) })
        do {
            _ = try await service.listRuns(owner: "o", repo: "r")
            XCTFail("expected throw")
        } catch let error as GitHubActionsError {
            XCTAssertEqual(error, .notSignedIn)
        } catch {
            XCTFail("unexpected \(error)")
        }
        XCTAssertTrue(GitHubActionsService.chineseMessage(status: 401, data: Data())
            .contains("重新登入"))
        XCTAssertTrue(GitHubActionsService.chineseMessage(status: 422, data: Data())
            .contains("workflow_dispatch"))
    }
}
