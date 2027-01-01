// RelayClient.swift
// The relay data plane. After pairing, the phone and the agent each open a
// WebSocket to `?relay=<token>` on the signaling host; the server bridges raw
// binary frames between the two. This client forwards frames in both
// directions and surfaces lifecycle events.
//
// The frames carry the SSH/SFTP/PTY stream (encrypted end-to-end), so the
// relay only ever sees ciphertext.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum RelayEvent: Sendable {
    case opened
    case frame(Data)
    case closed(code: Int, reason: String?)
    case failed(Error)
}

public actor RelayClient {
    private var task: URLSessionWebSocketTask?
    private let url: URL
    private let session: URLSession
    private var receiving = false

    public var onEvent: (@Sendable (RelayEvent) -> Void)?

    public init(url: URL, session: URLSession = .shared) {
        self.url = url
        self.session = session
    }

    /// Pin the relay server certificate (same server/fingerprint as
    /// signaling, DECISIONS section 19).
    public init(url: URL, certPin: String?) {
        self.url = url
        self.session = makePinnedSession(pin: certPin)
    }

    /// Set the event handler (actor-isolated assignment for callers).
    public func setOnEvent(_ handler: (@Sendable (RelayEvent) -> Void)?) {
        onEvent = handler
    }

    /// Deliver an event to the handler (actor-isolated; avoids optional-chaining
    /// call syntax that trips the Apple-side compiler).
    private func emit(_ event: RelayEvent) {
        onEvent?(event)
    }

    public func connect() {
        guard task == nil else { return }
        let t = session.webSocketTask(with: url)
        self.task = t
        #if canImport(FoundationNetworking)
        // swift-corelibs-foundation (Linux) has no URLSessionWebSocketTask.run();
        // resume() starts the task. Control messages (.ping) are also unavailable
        // there, so use the sendPing completion instead.
        t.resume()
        t.sendPing { [weak self] error in
            if let error {
                Task { await self?.emit(.failed(error)) }
            } else {
                Task { await self?.emit(.opened) }
            }
        }
        #else
        t.resume()
        // Initial ping confirms the connection; a successful pong is what we
        // surface as .opened (URLSessionWebSocketTask has no open callback).
        t.sendPing { [weak self] error in
            if let error {
                Task { await self?.emit(.failed(error)) }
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
                    await self.emit(.frame(data))
                case .success(.string(let s)):
                    await self.emit(.frame(Data(s.utf8)))
                case .failure(let error):
                    await self.emit(.failed(error))
                    await self.teardown()
                }
                await self.receiveLoop()
            }
        }
    }

    /// Forward a raw frame to the peer.
    public func sendFrame(_ data: Data) async throws {
        guard let task else { throw RelayError.notConnected }
        try await task.send(.data(data))
    }

    public func close(code: URLSessionWebSocketTask.CloseCode = .normalClosure, reason: String? = nil) {
        // Both Apple Darwin and swift-corelibs-foundation use cancel(with:reason:);
        // the close reason is Data, not String.
        task?.cancel(with: code, reason: reason?.data(using: .utf8))
        teardown()
    }

    /// True while the relay socket is open (or still connecting).
    public var isConnected: Bool {
        task != nil
    }

    private func teardown() {
        task?.cancel(with: .abnormalClosure, reason: nil)
        task = nil
        receiving = false
    }
}

public enum RelayError: Error, Equatable {
    case notConnected
}
