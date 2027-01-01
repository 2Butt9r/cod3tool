// BrowserFetchService.swift
// Browser tab networking (Butter 2027-01-02): the browser tab must see the
// network from the paired computer, so localhost dev sites work from the
// phone. Chosen mechanism (DECISIONS.md section 27): WKWebView with a
// custom scheme handler; every request is fetched by the desktop agent
// over the existing SSH exec channel (`cod3fetch`, same interception
// pattern as cod3search / cod3git, DECISIONS section 16 — no separate RPC,
// no phone-side proxy, no SSH dynamic forwarding surface to secure).
//
// Only the already-paired computer can be asked to fetch (the request
// rides the authenticated SSH session), and the agent only allows
// http/https. Known v1 limits: absolute-URL subresources and WebSockets
// (dev-server HMR) do not go through the scheme handler; relative
// resources — the localhost dev-site norm — do.

import Foundation
import Cod3ToolSSH

/// One HTTP request the browser tab asks the computer to make.
public struct BrowserFetchRequest: Codable, Equatable, Sendable {
    public var method: String
    public var url: String
    public var headers: [String: String]
    /// Base64 request body, nil for bodyless requests.
    public var bodyBase64: String?

    public init(method: String = "GET", url: String,
                headers: [String: String] = [:], bodyBase64: String? = nil) {
        self.method = method
        self.url = url
        self.headers = headers
        self.bodyBase64 = bodyBase64
    }
}

/// One HTTP response fetched by the computer.
public struct BrowserFetchResponse: Codable, Equatable, Sendable {
    public var status: Int
    public var headers: [String: String]
    public var bodyBase64: String
    /// Chinese error from the agent when the fetch itself failed
    /// (connection refused, DNS, timeout...). Status is 0 then.
    public var error: String?

    public var body: Data { Data(base64Encoded: bodyBase64) ?? Data() }
    public var mimeType: String {
        let raw = headers.first { $0.key.lowercased() == "content-type" }?.value
            ?? "text/html"
        return raw.split(separator: ";").first.map(String.init) ?? "text/html"
    }
}

public enum BrowserFetchError: LocalizedError, Equatable {
    case badAddress(String)
    case agentFailed(String)

    public var errorDescription: String? {
        switch self {
        case .badAddress(let message), .agentFailed(let message):
            return message
        }
    }
}

public final class BrowserFetchService: @unchecked Sendable {
    /// Runs one exec command string on the host and collects stdout.
    public typealias Exec = @Sendable (String) async throws -> (exitCode: Int32, stdout: Data, stderr: String)

    private let exec: Exec

    public init(exec: @escaping Exec) {
        self.exec = exec
    }

    /// Bridge the streaming SSH exec channel into a collecting call.
    public convenience init(service: SSHSessionService) {
        self.init(exec: { command in
            try await withCheckedThrowingContinuation { continuation in
                let box = FetchCollectBox(continuation: continuation)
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

    /// Fetch one URL through the paired computer.
    public func fetch(_ request: BrowserFetchRequest) async throws -> BrowserFetchResponse {
        let json = try JSONEncoder().encode(request)
        let command = "cod3fetch " + Self.encodeArg(json)
        let result = try await exec(command)
        guard let response = try? JSONDecoder().decode(
            BrowserFetchResponse.self, from: result.stdout
        ) else {
            throw BrowserFetchError.agentFailed(
                "電腦端瀏覽器轉發沒有回應，請確認電腦端是最新版後重試"
            )
        }
        if let error = response.error, !error.isEmpty {
            throw BrowserFetchError.agentFailed(error)
        }
        return response
    }

    /// base64url without padding, so the JSON survives any shell untouched.
    public static func encodeArg(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    // MARK: - Address bar input

    /// Turn address-bar text into a URL the computer should fetch.
    /// - Full http/https URL: used as-is.
    /// - localhost / IP / host:port (dev servers): http://
    /// - Bare domain (example.com): https://
    /// - Anything else: treated as a search query.
    public static func normalizeAddress(_ raw: String) -> URL? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.hasPrefix("http://") || text.hasPrefix("https://") {
            return URL(string: text)
        }
        let hostPart = text.split(separator: "/").first.map(String.init) ?? text
        let isLocal = hostPart.hasPrefix("localhost")
            || hostPart.hasPrefix("127.")
            || hostPart.hasPrefix("192.168.")
            || hostPart.hasPrefix("10.")
            || hostPart.contains(":")
        if isLocal, !text.contains(" ") {
            return URL(string: "http://" + text)
        }
        if hostPart.contains("."), !text.contains(" ") {
            return URL(string: "https://" + text)
        }
        let query = text.addingPercentEncoding(
            withAllowedCharacters: .urlQueryAllowed
        ) ?? text
        return URL(string: "https://duckduckgo.com/html/?q=" + query)
    }

    /// Chinese explanation for common fetch failures, shown in the tab
    /// instead of a blank page.
    public static func chineseMessage(for url: URL, error: Error) -> String {
        let host = url.host ?? url.absoluteString
        let detail = (error as? BrowserFetchError)?.errorDescription
            ?? error.localizedDescription
        if detail.contains("refused") || detail.contains("拒絕") {
            return "連不上 \(host)：電腦上這個 port 沒有網站，確認開發伺服器有啟動（例如 npm run dev）再重新整理。"
        }
        if detail.contains("timed out") || detail.contains("逾時") {
            return "連線 \(host) 逾時：網站可能還在啟動，等一下再重新整理。"
        }
        return "無法載入 \(host)：\(detail)"
    }
}

/// Collects streamed exec output and resumes exactly once.
private final class FetchCollectBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stdout = Data()
    private var stderr = Data()
    private var continuation: CheckedContinuation<(exitCode: Int32, stdout: Data, stderr: String), Error>?

    init(continuation: CheckedContinuation<(exitCode: Int32, stdout: Data, stderr: String), Error>) {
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
        let out = stdout
        let err = String(decoding: stderr, as: UTF8.self)
        lock.unlock()
        cont?.resume(returning: (exitCode, out, err))
    }

    func fail(_ error: Error) {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(throwing: error)
    }
}
