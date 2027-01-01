// SignalingClient.swift
// A thin WebSocket client for the signaling plane (pairing / register /
// heartbeat / status). Built on `URLSessionWebSocketTask`, which is available
// on both iOS and Linux, so this compiles and tests on Linux CI.
//
// The client is an actor: all state (the socket, the receive loop) is
// isolated, and callers `await` `send` / observe `onEvent`.
//
// All user-facing errors are in Chinese (繁體中文) per rules.md.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Events surfaced to the app from the signaling connection.
public enum SignalingEvent: Sendable {
    case opened
    case message(WireMessage)
    case closed(code: Int, reason: String?)
    case failed(SignalingError)
}

/// A signaling WebSocket connection.
public actor SignalingClient {
    private var task: URLSessionWebSocketTask?
    private let url: URL
    private let session: URLSession
    private var receiving = false

    /// Called for every decoded wire message (and lifecycle events).
    public var onEvent: (@Sendable (SignalingEvent) -> Void)?

    public init(url: URL, session: URLSession = .shared) {
        self.url = url
        self.session = session
    }

    /// Pin the signaling server certificate to the fingerprint from the
    /// pairing QR code (DECISIONS section 19). Nil pin = system default
    /// validation.
    public init(url: URL, certPin: String?) {
        self.url = url
        self.session = makePinnedSession(pin: certPin)
    }

    /// Set the event handler (actor-isolated assignment for callers).
    public func setOnEvent(_ handler: (@Sendable (SignalingEvent) -> Void)?) {
        onEvent = handler
    }

    /// Deliver an event to the handler (actor-isolated; avoids optional-chaining
    /// call syntax that trips the Apple-side compiler).
    private func emit(_ event: SignalingEvent) {
        onEvent?(event)
    }

    /// Open the connection and start the receive loop.
    public func connect() {
        guard task == nil else { return }
        let t = session.webSocketTask(with: url)
        self.task = t
        #if canImport(FoundationNetworking)
        // swift-corelibs-foundation (Linux) has no URLSessionWebSocketTask.run();
        // resume() starts the task. Control messages (.ping) are also unavailable
        // there, so use the sendPing completion instead.
        t.resume()
        // Initial ping confirms the connection is usable; success surfaces
        // as .opened, failure as .failed (URLSessionWebSocketTask has no
        // open callback).
        t.sendPing { [weak self] error in
            if let error {
                let sigErr = SignalingError.connectionFailed(
                    Self.chineseDescription(for: error)
                )
                Task { await self?.emit(.failed(sigErr)) }
            } else {
                Task { await self?.emit(.opened) }
            }
        }
        #else
        t.resume()
        // Initial ping confirms the connection is usable; success surfaces
        // as .opened, failure as .failed (URLSessionWebSocketTask has no
        // open callback).
        t.sendPing { [weak self] error in
            if let error {
                let sigErr = SignalingError.connectionFailed(
                    Self.chineseDescription(for: error)
                )
                Task { await self?.emit(.failed(sigErr)) }
            } else {
                Task { await self?.emit(.opened) }
            }
        }
        #endif
        receiveLoop()
    }

    private func receiveLoop() {
        guard !receiving, let task else { return }
        receiving = true
        task.receive { [weak self] result in
            Task { [weak self] in
                guard let self else { return }
                switch result {
                case .success(.data(let data)):
                    if let msg = try? WireMessage.decode(data) {
                        await self.emit(.message(msg))
                    } else {
                        await self.emit(.failed(
                            .messageDecodeFailed("伺服器送來的訊息格式不正確")))
                    }
                case .success(.string(let s)):
                    if let msg = try? WireMessage.decode(Data(s.utf8)) {
                        await self.emit(.message(msg))
                    } else {
                        await self.emit(.failed(
                            .messageDecodeFailed("伺服器送來的訊息格式不正確")))
                    }
                case .failure(let error):
                    let sigErr = SignalingError.disconnected(
                        Self.chineseDescription(for: error))
                    await self.emit(.failed(sigErr))
                    await self.teardown()
                }
                await self.receiveLoop()
            }
        }
    }

    /// Send a wire message as JSON.
    public func send(_ message: WireMessage) async throws {
        guard let task else { throw SignalingError.notConnected }
        let data = try message.encode()
        do {
            try await task.send(.data(data))
        } catch {
            throw SignalingError.sendFailed(Self.chineseDescription(for: error))
        }
    }

    /// Close the connection cleanly.
    public func close(code: URLSessionWebSocketTask.CloseCode = .normalClosure, reason: String? = nil) {
        // Both Apple Darwin and swift-corelibs-foundation use cancel(with:reason:);
        // the close reason is Data, not String.
        task?.cancel(with: code, reason: reason?.data(using: .utf8))
        teardown()
    }

    private func teardown() {
        task?.cancel(with: .abnormalClosure, reason: nil)
        task = nil
        receiving = false
    }

    // MARK: - Chinese error mapping

    /// Map a low-level error to a user-facing Chinese description.
    static func chineseDescription(for error: Error) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet:
                return "網路連線已中斷，請檢查 Wi-Fi 或行動網路是否有連上"
            case .networkConnectionLost:
                return "網路連線中斷，請檢查網路後重試"
            case .timedOut:
                return "連線逾時，請檢查網路或稍後重試"
            case .cannotFindHost:
                return "找不到伺服器，請檢查網路連線"
            case .cannotConnectToHost:
                return "無法連線到伺服器，請確認電腦端有沒有在跑"
            case .resourceUnavailable:
                return "伺服器暫時無法連線，請稍後重試"
            case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
                return "安全連線失敗：伺服器憑證與配對時記下的不一致，請在電腦端重新顯示 QR 碼並重新掃描配對"
            default:
                return "連線失敗（錯誤碼 \(urlError.code.rawValue)），請檢查網路後重試"
            }
        }
        return "發生未知錯誤，請稍後重試"
    }
}

/// Signaling connection errors with user-facing Chinese messages.
public struct SignalingError: Error, Equatable, Sendable {
    public let kind: Kind
    public let detail: String

    public enum Kind: Equatable, Sendable {
        case notConnected
        case connectionFailed
        case disconnected
        case messageDecodeFailed
        case sendFailed
        case serverError
    }

    public init(kind: Kind, detail: String = "") {
        self.kind = kind
        self.detail = detail
    }

    // Convenience constructors
    public static let notConnected = SignalingError(kind: .notConnected, detail: "尚未連線到伺服器")
    public static func connectionFailed(_ detail: String) -> SignalingError {
        SignalingError(kind: .connectionFailed, detail: detail)
    }
    public static func disconnected(_ detail: String) -> SignalingError {
        SignalingError(kind: .disconnected, detail: detail)
    }
    public static func messageDecodeFailed(_ detail: String) -> SignalingError {
        SignalingError(kind: .messageDecodeFailed, detail: detail)
    }
    public static func sendFailed(_ detail: String) -> SignalingError {
        SignalingError(kind: .sendFailed, detail: detail)
    }
    public static func serverError(_ detail: String) -> SignalingError {
        SignalingError(kind: .serverError, detail: detail)
    }

    /// User-facing Chinese message.
    public var localizedDescription: String {
        switch kind {
        case .notConnected:
            return "尚未連線到伺服器，請先連線再試"
        case .connectionFailed:
            return "連線失敗：\(detail)"
        case .disconnected:
            return "連線已中斷：\(detail)"
        case .messageDecodeFailed:
            return "訊息解析失敗：\(detail)"
        case .sendFailed:
            return "傳送訊息失敗：\(detail)"
        case .serverError:
            return "伺服器錯誤：\(detail)"
        }
    }
}
