// RelayTransport.swift
// A `Transport` (Cod3ToolCore) backed by the relay data plane (`RelayClient`).
//
// This is what lets the SSH stack (Cod3ToolSSH) run over the WSS relay: the
// relay bridges raw binary frames between the phone and the agent, and the
// agent's local SSH server terminates the stream.
//
// Two usage modes:
// - Fresh connection: `connect()` opens the relay and waits for `.opened`.
// - Handoff: the relay is already open (e.g. HostsViewModel opened it to
//   confirm pairing). `connect()` just installs the frame handler and
//   returns immediately.

import Foundation

public final class RelayTransport: Transport, @unchecked Sendable {
    public var onChunk: ((Data) -> Void)?

    /// Optional observer for relay lifecycle events (opened/failed/closed).
    /// The frame events are consumed by this transport and are not forwarded.
    public var onLifecycle: (@Sendable (RelayEvent) -> Void)?

    private let client: RelayClient
    private let lock = NSLock()
    private var openContinuation: CheckedContinuation<Void, Error>?
    private var pendingFailure: Error?

    public init(client: RelayClient) {
        self.client = client
    }

    public func connect() async throws {
        let alreadyOpen = await client.isConnected
        // Always install the frame handler (replaces whatever handler the
        // previous owner had set).
        await client.setOnEvent { [weak self] event in
            guard let self else { return }
            switch event {
            case .frame(let data):
                self.onChunk?(data)
            case .opened:
                self.resumeOpen()
                self.onLifecycle?(event)
            case .failed(let error):
                self.failOpen(error)
                self.onLifecycle?(event)
            case .closed(let code, let reason):
                self.onLifecycle?(.closed(code: code, reason: reason))
            }
        }
        guard !alreadyOpen else { return }
        // Kick off the socket; the ping callback delivers .opened/.failed.
        await client.connect()
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            lock.lock()
            openContinuation = cont
            let pending = pendingFailure
            pendingFailure = nil
            lock.unlock()
            if let pending {
                cont.resume(throwing: pending)
            }
        }
    }

    public func send(_ data: Data) async throws {
        try await client.sendFrame(data)
    }

    public func close() async {
        await client.close()
    }

    private func resumeOpen() {
        lock.lock()
        let cont = openContinuation
        openContinuation = nil
        lock.unlock()
        cont?.resume()
    }

    private func failOpen(_ error: Error) {
        lock.lock()
        if let cont = openContinuation {
            openContinuation = nil
            lock.unlock()
            cont.resume(throwing: error)
        } else {
            pendingFailure = error
            lock.unlock()
        }
    }
}
