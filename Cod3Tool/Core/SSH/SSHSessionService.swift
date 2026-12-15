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

    /// Close the SFTP channel, the SSH session, and the relay transport.
    public func close() async {
        await adapter.close()
    }
}
