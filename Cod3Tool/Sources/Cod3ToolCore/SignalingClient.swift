// SignalingClient.swift
// A thin WebSocket client for the signaling plane (pairing / register /
// heartbeat / status). Built on `URLSessionWebSocketTask`, which is available
// on both iOS and Linux, so this compiles and tests on Linux CI.
//
// The client is an actor: all state (the socket, the receive loop) is
// isolated, and callers `await` `send` / observe `onMessage`.

import Foundation

/// Events surfaced to the app from the signaling connection.
public enum SignalingEvent: Sendable {
    case opened
    case message(WireMessage)
    case closed(code: Int, reason: String?)
    case failed(Error)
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

    /// Open the connection and start the receive loop.
    public func connect() {
        guard task == nil else { return }
        let t = session.webSocketTask(with: url)
        self.task = t
        t.run()
        t.send { [weak self] error in
            if let error {
                Task { await self?.onEvent(.failed(error)) }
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
                    if let msg = try? WireMessage.decode(data) {
                        await self.onEvent(.message(msg))
                    }
                case .success(.string(let s)):
                    if let msg = try? WireMessage.decode(Data(s.utf8)) {
                        await self.onEvent(.message(msg))
                    }
                case .failure(let error):
                    await self.onEvent(.failed(error))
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
        try await task.send(.data(data))
    }

    /// Close the connection cleanly.
    public func close(code: URLSessionWebSocketTask.CloseCode = .normalClosure, reason: String? = nil) {
        task?.cancel(with: code, reason: reason)
        teardown()
    }

    private func teardown() {
        task?.cancel(with: .abnormalClosure, reason: nil)
        task = nil
        receiving = false
    }
}

public enum SignalingError: Error, Equatable {
    case notConnected
}
