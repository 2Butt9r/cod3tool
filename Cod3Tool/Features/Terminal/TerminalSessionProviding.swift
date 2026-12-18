// TerminalSessionProviding.swift
// Protocol so TerminalView can render any shell-backed session: the
// standalone Cod3ToolSSH `TerminalSession` (own transport) or a
// `RelayShellSession` riding an already-connected SSHSessionService.

import Foundation
import Cod3ToolSSH

public protocol TerminalSessionProviding: AnyObject, Sendable {
    var onOutput: ((Data) -> Void)? { get set }
    var onExit: ((Int32) -> Void)? { get set }
    func write(_ data: Data) async throws
    func resize(cols: UInt16, rows: UInt16) async throws
    func disconnect() async
}

extension TerminalSession: TerminalSessionProviding {}

/// A shell channel on top of an existing SSHSessionService connection:
/// one instance per Terminal tab (todo: Terminal 一個分頁就是一個 session).
final class RelayShellSession: @unchecked Sendable, TerminalSessionProviding {
    private let service: SSHSessionService
    private let lock = NSLock()
    private var channelID: UInt32?

    var onOutput: ((Data) -> Void)?
    var onExit: ((Int32) -> Void)?

    init(service: SSHSessionService) {
        self.service = service
    }

    /// Open the PTY-backed shell channel. Safe to call once per instance.
    func start() async throws {
        lock.lock()
        guard channelID == nil else { lock.unlock(); return }
        lock.unlock()
        let id = try await service.shell(
            onData: { _, data in self.onOutput?(data) },
            onExit: { code in self.onExit?(code) }
        )
        lock.lock()
        channelID = id
        lock.unlock()
    }

    func write(_ data: Data) async throws {
        lock.lock()
        let id = channelID
        lock.unlock()
        guard let id else { throw RelayShellError.notStarted }
        try await service.send(id, data)
    }

    func resize(cols: UInt16, rows: UInt16) async throws {
        lock.lock()
        let id = channelID
        lock.unlock()
        guard let id else { return }
        try? await service.resize(id, cols: cols, rows: rows)
    }

    func disconnect() async {
        lock.lock()
        let id = channelID
        channelID = nil
        lock.unlock()
        guard let id else { return }
        await service.closeChannel(id)
    }

    enum RelayShellError: Error { case notStarted }
}