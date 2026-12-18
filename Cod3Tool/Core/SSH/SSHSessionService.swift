// SSHSessionService.swift
// App-layer service that opens the full SSH/SFTP stack over the relay:
// RelayClient (data plane) -> RelayTransport -> SSHChannelProviderAdapter
// (SSH handshake, user "cod3") -> SFTPClient.
//
// The relay is usually already open when this runs (HostsViewModel opened it
// to confirm pairing), so RelayTransport just hands the byte stream to the
// adapter.

import Foundation
import Cod3ToolCore
import Cod3ToolSSH

public final class SSHSessionService: @unchecked Sendable {
    public enum SSHSessionError: LocalizedError {
        case keyProvider(Error)
        case setup(String)

        public var errorDescription: String? {
            switch self {
            case .keyProvider(let error): return error.localizedDescription
            case .setup(let message): return message
            }
        }
    }

    public let transport: RelayTransport
    private let adapter: SSHChannelProviderAdapter
    public private(set) var sftp: SFTPClient?

    private let lock = NSLock()
    private var started = false

    public init(relayClient: RelayClient, keyProvider: SSHDeviceKeyProviding) throws {
        self.transport = RelayTransport(client: relayClient)
        let credentials: SSHCredentials
        do {
            credentials = try SSHCredentials(
                username: keyProvider.username,
                privateKeyPEM: keyProvider.privateKeyPEM()
            )
        } catch {
            throw SSHSessionError.keyProvider(error)
        }
        do {
            self.adapter = try SSHChannelProviderAdapter(
                transport: transport,
                credentials: credentials
            )
        } catch {
            throw SSHSessionError.setup("無法解讀 SSH 金鑰")
        }
    }

    /// Open the transport + SSH handshake + SFTP channel.
    public func start() async throws {
        lock.lock()
        guard !started else {
            lock.unlock()
            return
        }
        started = true
        lock.unlock()
        try await adapter.connect()
        let client = SFTPClient(provider: adapter)
        try await client.connect()
        lock.lock()
        sftp = client
        lock.unlock()
    }

    /// Open an exec channel that runs `command` on the remote (e.g.
    /// `cod3search <query>`). stdout/stderr chunks are delivered to
    /// `onData`; the remote exit status (or -1 if the channel closed
    /// without one) is delivered to `onExit`. Returns the SSH channel id.
    public func exec(
        _ command: String,
        onData: @escaping @Sendable (SSHChannelDataKind, Data) -> Void,
        onExit: @escaping @Sendable (Int32) -> Void
    ) async throws -> UInt32 {
        try await adapter.exec(command, onData: onData, onExit: onExit)
    }

    /// Open an interactive shell channel (PTY-backed) on the existing SSH
    /// connection. stdout/stderr chunks are delivered to `onData`; the remote
    /// exit status (or -1 if the channel closed without one) to `onExit`.
    /// Returns the SSH channel id.
    public func shell(
        onData: @escaping @Sendable (SSHChannelDataKind, Data) -> Void,
        onExit: @escaping @Sendable (Int32) -> Void
    ) async throws -> UInt32 {
        try await adapter.shell(onData: onData, onExit: onExit)
    }

    /// Send raw bytes on an already-open channel (e.g. a terminal tab).
    public func send(_ channel: UInt32, _ data: Data) async throws {
        try await adapter.send(channel, data)
    }

    /// Send a window-change (PTY resize) request on an open channel.
    public func resize(_ channel: UInt32, cols: UInt16, rows: UInt16) async throws {
        try await adapter.resize(channel, cols: cols, rows: rows)
    }

    /// Close a single channel (e.g. a terminal tab) without tearing down the
    /// whole SSH session.
    public func closeChannel(_ channel: UInt32) async {
        await adapter.closeChannel(channel)
    }

    /// Close the SFTP channel, the SSH session, and the relay transport.
    public func close() async {
        await adapter.close()
    }
}
