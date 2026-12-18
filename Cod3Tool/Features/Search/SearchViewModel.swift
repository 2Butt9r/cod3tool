// SearchViewModel.swift
// Recursive filename + content search (todo: 檔案搜尋). Runs
// `cod3search <query>` on the agent over an SSH exec channel and parses
// the streamed JSON lines into tappable results.
//
// The agent's search root is the SFTP jail (same as the SFTP root), so a
// result's relative path opens over SFTP as "/" + path.

import Foundation
import Combine
import Cod3ToolSSH
import Cod3ToolCore

/// One search result, decoded from the agent's JSON line:
/// {"path":"a/b.txt","line":12,"matchType":"content","lineContent":"..."}
struct Cod3SearchResult: Identifiable, Decodable {
    enum MatchType: String, Decodable {
        case name
        case content
    }

    /// Relative to the agent's search root (== the SFTP jail), forward slashes.
    let path: String
    /// 1-based line number for content matches; 0 for filename matches.
    let line: Int
    let matchType: MatchType
    /// The matching line, trimmed (content matches only).
    let lineContent: String?

    var id: String { "\(path)#\(line)#\(matchType.rawValue)" }

    /// SFTP path for opening the file (search root == SFTP root "/").
    var sftpPath: String { "/" + path }

    /// Last path component, for display.
    var fileName: String {
        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
        if let slash = trimmed.lastIndex(of: "/") {
            return String(trimmed[trimmed.index(after: slash)...])
        }
        return trimmed
    }
}

@MainActor
final class SearchViewModel: ObservableObject {
    @Published private(set) var results: [Cod3SearchResult] = []
    @Published private(set) var isSearching = false
    @Published private(set) var errorMessage: String?

    private let service: SSHSessionService
    /// Bumped on every search/stop so a stale channel's callbacks are dropped.
    private var searchId = UUID()
    /// Incomplete trailing line from the exec stream (the agent flushes one
    /// JSON object per line, but chunks may split lines).
    private var buffer = Data()

    init(service: SSHSessionService) {
        self.service = service
    }

    /// Start a new search, replacing any in-flight one.
    func search(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let id = UUID()
        searchId = id
        results = []
        errorMessage = nil
        buffer = Data()
        isSearching = true
        Task { [weak self] in
            await self?.run(query: trimmed, id: id)
        }
    }

    /// Mark the in-flight search as stale and stop showing progress. (The
    /// exec channel itself cannot be closed from the client; its remaining
    /// output is dropped via `searchId`.)
    func stop() {
        searchId = UUID()
        buffer = Data()
        isSearching = false
    }

    private func run(query: String, id: UUID) async {
        do {
            _ = try await service.exec("cod3search \(query)") { [weak self] kind, data in
                Task { @MainActor [weak self] in
                    guard let self, self.searchId == id else { return }
                    switch kind {
                    case .stderr:
                        // Strict UTF-8: non-UTF-8 output shows an encoding
                        // error instead of garbled text (rules.md §7).
                        if let decoded = try? FileTextCodec.decode(data) {
                            let text = decoded
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                            if !text.isEmpty { self.errorMessage = text }
                        } else {
                            self.errorMessage =
                                "編碼錯誤：remote 輸出非有效 UTF-8，已拒絕顯示以避免亂碼"
                        }
                    default:
                        self.append(data)
                    }
                }
            } onExit: { [weak self] code in
                Task { @MainActor [weak self] in
                    guard let self, self.searchId == id else { return }
                    self.flushRemainder()
                    self.isSearching = false
                    if code != 0 && self.errorMessage == nil {
                        self.errorMessage = code == 2 ? "請輸入搜尋關鍵字" : "搜尋失敗（exit \(code)）"
                    }
                }
            }
        } catch {
            guard self.searchId == id else { return }
            self.isSearching = false
            self.errorMessage = error.localizedDescription
        }
    }

    // MARK: - Line assembly

    private func append(_ data: Data) {
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer.prefix(upTo: nl)
            buffer = Data(buffer.suffix(from: buffer.index(after: nl)))
            parseLine(line)
        }
    }

    private func flushRemainder() {
        guard !buffer.isEmpty else { return }
        let rest = buffer
        buffer = Data()
        parseLine(rest)
    }

    private func parseLine(_ data: Data) {
        guard !data.isEmpty else { return }
        if let result = try? JSONDecoder().decode(Cod3SearchResult.self, from: data) {
            results.append(result)
        }
    }
}