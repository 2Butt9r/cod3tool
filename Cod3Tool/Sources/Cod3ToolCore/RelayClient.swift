// RelayClient.swift
// The relay data plane. After pairing, the phone and the agent each open a
// WebSocket to `?relay=<token>` on the signaling host; the server bridges raw
// binary frames between the two. This client forwards frames in both
// directions and surfaces lifecycle events.
//
// The frames carry the SSH/SFTP/PTY stream (encrypted end-to-end), so the
// relay only ever sees ciphertext.

import Foundation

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

    /// Set the event handler (actor-isolated assignment for callers).
    public func setOnEvent(_ handler: (@Sendable (RelayEvent) -> Void)?) {
        onEvent = handler
    }

    public func connect() {
        guard task == nil else { return }
        let t = session.webSocketTask(with: url)
        self.task = t
        t.run()
        // Initial ping confirms the connection; a successful send is what we
        // surface as .opened (URLSessionWebSocketTask has no open callback).
        t.send(.ping) { [weak self] error in
            if let error {
                Task { await self?.onEvent(.failed(error)) }
            } else {
                Task { await self?.onEvent(.opened) }
            }
        }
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
                    await self.onEvent(.frame(data))
                case .success(.string(let s)):
                    await self.onEvent(.frame(Data(s.utf8)))
                case .failure(let error):
                    await self.onEvent(.failed(error))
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
        task?.cancel(with: code, reason: reason)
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
