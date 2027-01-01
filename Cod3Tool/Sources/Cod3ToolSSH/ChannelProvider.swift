//
//  ChannelProvider.swift
//  Cod3ToolSSH
//
//  An `SSHChannelProvider` adapter backed by its own NIOSSH session, so an
//  `SFTPClient` can open a raw session channel (subsystem "sftp") and move
//  raw bytes in both directions.
//
//  Design notes (mirrors the bridging verified in SSHClient.swift):
//  - `SSHClient` only exposes `exec` and keeps its `EmbeddedChannel`,
//    `NIOSSHHandler`, auth delegates, and key parser private, so this file
//    builds its own minimal NIOSSH client bridge: `EmbeddedChannel` +
//    `NIOSSHHandler` + transport wiring + a lock-guarded `SerialExecutor`
//    (an `EmbeddedChannel`/`EmbeddedEventLoop` is not thread-safe, and the
//    transport read loop may call `onChunk` from a background thread).
//  - The adapter owns a SEPARATE `Transport` and therefore a separate SSH
//    connection from any `SSHClient` exec session. One `Transport` feeds
//    exactly one NIOSSH session, so sharing is not possible without
//    modifying `SSHClient`; an independent connection is the simplest and
//    most reliable option.
//  - Child channels are opened with
//    `NIOSSHHandler.createChannel(promise:handler:)`; the initializer
//    installs a `ChannelInboundHandler<SSHChannelData>` that sends the
//    subsystem request on `channelActive`, forwards `SSHChannelData`
//    (stdout/stderr/ext) to the caller's callback, and captures
//    `SSHChannelRequestEvent.ExitStatus` for the exit callback.
//  - The child channel id is read from the child channel's `channelID`
//    (`ChannelID`, an `Int` typealias in NIOSSH).

import Foundation
import NIOCore
import NIOEmbedded
import NIOSSH
import Crypto
import Cod3ToolCore

// MARK: - SSHChannelProviderAdapter

/// An `SSHChannelProvider` that opens raw session channels on its own SSH
/// connection.
///
/// Usage:
/// ```swift
/// let adapter = try SSHChannelProviderAdapter(
///     transport: transport,
///     credentials: credentials
/// )
/// try await adapter.connect()
/// let sftp = SFTPClient(provider: adapter)
/// try await sftp.connect()
/// ```
public final class SSHChannelProviderAdapter: SSHChannelProvider, @unchecked Sendable {
    /// Errors surfaced by the adapter.
    public enum AdapterError: Error, Sendable {
        case notConnected
        case alreadyClosed
        case channelClosed
        case channelOpenFailed
        case keyParseFailed(reason: String)
        case hostKeyRejected
        case hostKeyChanged
        case authenticationFailed
    }

    /// How to validate the server host key during the handshake.
    public enum HostKeyPolicy: Sendable {
        /// Remember the first host key we see and require the same key on
        /// subsequent connections (in-memory for this instance).
        case trustOnFirstUse
        /// Never trust any host key; the handshake always fails.
        case reject
    }

    private var transport: Transport
    private let username: String
    private let privateKey: NIOSSHPrivateKey
    private let hostKeyPolicy: HostKeyPolicy

    private let executor = ChannelProviderSerialExecutor()
    let stateLock = NSLock()
    private var channel: EmbeddedChannel?
    private var sendChain: Task<Void, Never>?
    private var closed = false
    var firstError: Error?

    /// Open child channels, keyed by their SSH channel id.
    private let channelsLock = NSLock()
    private var channels: [UInt32: OpenChannel] = [:]
    private var nextChannelId: UInt32 = 0

    /// Create an adapter. The transport is not connected yet; call
    /// `connect()`.
    public init(
        transport: Transport,
        credentials: SSHCredentials,
        hostKeyPolicy: HostKeyPolicy = .trustOnFirstUse
    ) throws {
        self.transport = transport
        self.username = credentials.username
        self.privateKey = try Self.parseEd25519Key(pem: credentials.privateKeyPEM)
        self.hostKeyPolicy = hostKeyPolicy
    }

    /// Establish the transport connection and start the SSH handshake.
    ///
    /// The handshake (version exchange, KEX, user auth) proceeds as bytes
    /// flow through the transport; it is not observed directly. `openChannel`
    /// may be called immediately: NIOSSH queues the channel request
    /// internally and creates the child channel once auth succeeds. If the
    /// handshake fails, the pending channel promise fails and the stored
    /// connection error is thrown.
    public func connect() async throws {
        try await executor.run {
            guard self.channel == nil else { return }
            guard !self.closed else { throw AdapterError.alreadyClosed }

            let ssh = NIOSSHHandler(
                role: .client(
                    SSHClientConfiguration(
                        userAuthDelegate: AdapterPublicKeyAuthDelegate(
                            username: self.username,
                            privateKey: self.privateKey
                        ),
                        serverAuthDelegate: AdapterHostKeyDelegate(policy: self.hostKeyPolicy)
                    )
                ),
                allocator: ByteBufferAllocator(),
                inboundChildChannelInitializer: nil
            )
            let channel = EmbeddedChannel(handler: ssh)
            // EmbeddedChannel is not active until connect() is called;
            // this flips isActive and fires channelActive so the SSH
            // handler sends its version string and starts the handshake.
            channel.connect(
                to: try SocketAddress(ipAddress: "127.0.0.1", port: 22),
                promise: nil
            )
            channel.closeFuture.whenComplete { [weak self] _ in
                guard let self else { return }
                self.stateLock.lock()
                if self.firstError == nil {
                    self.firstError = AdapterError.notConnected
                }
                self.stateLock.unlock()
            }
            self.channel = channel
        }

        // Wire the transport: inbound chunks are fed into the channel;
        // outbound bytes are drained and sent after every pump.
        transport.onChunk = { [weak self] chunk in
            self?.feed(chunk)
        }
        try await transport.connect()
        self.pump()
    }

    /// Close the SSH connection and the underlying transport.
    public func close() async {
        try? await executor.run {
            self.stateLock.lock()
            let wasClosed = self.closed
            self.closed = true
            self.stateLock.unlock()
            guard !wasClosed, let channel = self.channel else { return }
            try? channel.finish()
        }
        self.channelsLock.lock()
        let open = Array(self.channels.values)
        self.channels = [:]
        self.channelsLock.unlock()
        for openChannel in open {
            openChannel.onExit(-1)
        }
        await transport.close()
    }

    // MARK: SSHChannelProvider

    /// Open a session channel, send the subsystem request, and install the
    /// raw data/exit callbacks. Returns the SSH channel id.
    public func openChannel(
        subsystem: String,
        onData: @escaping @Sendable (SSHChannelDataKind, Data) -> Void,
        onExit: @escaping @Sendable (Int32) -> Void
    ) async throws -> UInt32 {
        try await self.openSessionChannel(
            handler: SubsystemChannelHandler(subsystem: subsystem, onData: onData, onExit: onExit),
            onData: onData,
            onExit: onExit
        )
    }

    /// Open an exec session channel that runs `command` on the remote.
    /// stdout/stderr chunks are delivered to `onData`; the remote exit status
    /// (or -1 if the channel closed without one) is delivered to `onExit`.
    /// Returns the channel id.
    public func exec(
        _ command: String,
        onData: @escaping @Sendable (SSHChannelDataKind, Data) -> Void,
        onExit: @escaping @Sendable (Int32) -> Void
    ) async throws -> UInt32 {
        try await self.openSessionChannel(
            handler: ExecChannelHandler(command: command, onData: onData, onExit: onExit),
            onData: onData,
            onExit: onExit
        )
    }

    /// Open an interactive shell session channel (requests a PTY-backed
    /// shell on the remote). stdout/stderr chunks are delivered to
    /// `onData`; the remote exit status (or -1 if the channel closed
    /// without one) is delivered to `onExit`. Returns the channel id.
    public func shell(
        onData: @escaping @Sendable (SSHChannelDataKind, Data) -> Void,
        onExit: @escaping @Sendable (Int32) -> Void
    ) async throws -> UInt32 {
        try await self.openSessionChannel(
            handler: ShellChannelHandler(onData: onData, onExit: onExit),
            onData: onData,
            onExit: onExit
        )
    }

    /// Shared channel-open path. The returned id is assigned locally
    /// (NIOSSH child channels do not expose their wire channel id).
    private func openSessionChannel(
        handler: ChannelHandler,
        onData: @escaping @Sendable (SSHChannelDataKind, Data) -> Void,
        onExit: @escaping @Sendable (Int32) -> Void
    ) async throws -> UInt32 {
        try await withCheckedThrowingContinuation { continuation in
            self.executor.queue {
                guard let channel = self.channel else {
                    continuation.resume(throwing: AdapterError.notConnected)
                    return
                }
                guard !self.closed else {
                    continuation.resume(throwing: AdapterError.alreadyClosed)
                    return
                }
                let sshPromise = channel.eventLoop.makePromise(of: Channel.self)
                self.sshHandler(channel).createChannel(sshPromise) { childChannel, channelType in
                    guard channelType == .session else {
                        return channel.eventLoop.makeFailedFuture(AdapterError.channelOpenFailed)
                    }
                    return childChannel.eventLoop.makeCompletedFuture {
                        try childChannel.pipeline.syncOperations.addHandler(handler)
                    }
                }
                sshPromise.futureResult.assumeIsolatedUnsafeUnchecked().whenSuccess { childChannel in
                    self.channelsLock.lock()
                    self.nextChannelId &+= 1
                    let id = self.nextChannelId
                    self.channels[id] = OpenChannel(
                        childChannel: childChannel,
                        onData: onData,
                        onExit: onExit
                    )
                    self.channelsLock.unlock()
                    continuation.resume(returning: id)
                }
                sshPromise.futureResult.assumeIsolatedUnsafeUnchecked().whenFailure { error in
                    self.stateLock.lock()
                    let connectionError = self.firstError
                    self.stateLock.unlock()
                    continuation.resume(throwing: connectionError ?? error)
                }
            }
            self.pump()
        }
    }

    /// Send a window-change (PTY resize) request on an open channel.
    public func resize(_ channel: UInt32, cols: UInt16, rows: UInt16) async throws {
        self.channelsLock.lock()
        let openChannel = self.channels[channel]
        self.channelsLock.unlock()
        guard let openChannel else { throw AdapterError.channelClosed }

        let request = SSHChannelRequestEvent.WindowChangeRequest(
            terminalCharacterWidth: Int(cols),
            terminalRowHeight: Int(rows),
            terminalPixelWidth: 0,
            terminalPixelHeight: 0
        )
        let childChannel = openChannel.childChannel
        self.executor.queue {
            _ = childChannel.triggerUserOutboundEvent(request)
        }
        self.pump()
    }

    /// Close a single channel (e.g. a terminal tab) without tearing down
    /// the whole SSH session.
    public func closeChannel(_ channel: UInt32) async {
        self.channelsLock.lock()
        let openChannel = self.channels.removeValue(forKey: channel)
        self.channelsLock.unlock()
        guard let openChannel else { return }
        let childChannel = openChannel.childChannel
        self.executor.queue {
            childChannel.close(promise: nil)
        }
        self.pump()
    }

    /// Send raw bytes on an already-open channel.
    public func send(_ channel: UInt32, _ data: Data) async throws {
        self.channelsLock.lock()
        let openChannel = self.channels[channel]
        self.channelsLock.unlock()
        guard let openChannel else { throw AdapterError.channelClosed }

        let childChannel = openChannel.childChannel
        self.executor.queue {
            var buffer = childChannel.allocator.buffer(capacity: data.count)
            buffer.writeBytes(data)
            let payload = SSHChannelData(type: .channel, data: .byteBuffer(buffer))
            childChannel.writeAndFlush(NIOAny(payload), promise: nil)
        }
        self.pump()
    }

    // MARK: Bridging

    /// Feed one inbound chunk into the channel. Called from the transport's
    /// read thread (possibly re-entrantly); serialized through the executor.
    func feed(_ data: Data) {
        self.executor.queue {
            guard let channel = self.channel, channel.isActive else { return }
            var buffer = channel.allocator.buffer(capacity: data.count)
            buffer.writeBytes(data)
            do {
                try channel.writeInbound(buffer)
                channel.pipeline.fireChannelReadComplete()
            } catch {
                // Channel already closed; drop the chunk.
            }
        }
        self.pump()
    }

    /// Run all queued channel work on the calling thread, then push any
    /// outbound bytes to the transport.
    private func pump() {
        self.executor.queue { [weak self] in
            guard let self else { return }
            for _ in 0..<8 {
                self.channel?.embeddedEventLoop.run()
                self.drainOutbound()
            }
        }
    }

    /// Drain buffered outbound bytes and send them over the transport.
    /// Must run on the same thread as the channel (see `pump`).
    private func drainOutbound() {
        guard let channel = self.channel else { return }
        while let buffer = try? channel.readOutbound(as: ByteBuffer.self) {
            guard buffer.readableBytes > 0 else { continue }
            let bytes = Data(buffer.getBytes(at: buffer.readerIndex, length: buffer.readableBytes) ?? [])
            let previous = self.sendChain
            self.sendChain = Task { [transport] in
                _ = await previous?.value
                try? await transport.send(bytes)
            }
        }
    }

    private func sshHandler(_ channel: EmbeddedChannel) -> NIOSSHHandler {
        do {
            return try channel.pipeline.syncOperations.handler(type: NIOSSHHandler.self)
        } catch {
            fatalError("NIOSSHHandler missing from pipeline: \(error)")
        }
    }

    // MARK: ed25519 key parsing

    /// Parse an ed25519 private key from PEM. NIOSSH has no PEM parser of
    /// its own, so we support the two common unencrypted encodings directly.
    /// (Same logic as `SSHClient.parseEd25519Key`, which is private.)
    static func parseEd25519Key(pem: String) throws -> NIOSSHPrivateKey {
        let base64 = try extractPEMBase64(pem: pem)
        guard let der = Data(base64Encoded: base64) else {
            throw AdapterError.keyParseFailed(reason: "invalid base64 in PEM body")
        }
        let key: Curve25519.Signing.PrivateKey
        if pem.contains("OPENSSH PRIVATE KEY") {
            key = try parseOpenSSHPrivateKey(der)
        } else {
            key = try parsePKCS8Ed25519(der)
        }
        return NIOSSHPrivateKey(ed25519Key: key)
    }

    private static func extractPEMBase64(pem: String) throws -> String {
        let lines = pem.split(separator: "\n").map { line -> String in
            String(line.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        guard let begin = lines.firstIndex(where: { $0.hasPrefix("-----BEGIN") }),
              let end = lines.firstIndex(where: { $0.hasPrefix("-----END") }),
              end > begin
        else {
            throw AdapterError.keyParseFailed(reason: "no PEM block found")
        }
        let body = lines[(begin + 1)..<end].joined()
        guard !body.isEmpty else {
            throw AdapterError.keyParseFailed(reason: "empty PEM body")
        }
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=")
        guard Set(body).isSubset(of: allowed) else {
            throw AdapterError.keyParseFailed(reason: "invalid base64 characters")
        }
        return body
    }

    /// OpenSSH private key format (unencrypted only):
    /// "openssh-key-v1\0", string ciphername ("none"), string kdfname
    /// ("none"), string kdfoptions, uint32 nkeys, string publickey blob,
    /// string private section { uint32 checkint x2, string keytype,
    /// string pubkey, string secret(64), string comment, padding }.
    /// SSH strings are uint32 length + bytes.
    private static func parseOpenSSHPrivateKey(_ der: Data) throws -> Curve25519.Signing.PrivateKey {
        var reader = AdapterASN1Reader(der)
        let magic = try reader.readBytes(15)
        guard magic == Data([0x6f, 0x70, 0x65, 0x6e, 0x73, 0x73, 0x68, 0x2d,
                             0x6b, 0x65, 0x79, 0x2d, 0x76, 0x31, 0x00]) else {
            throw AdapterError.keyParseFailed(reason: "not an OpenSSH private key")
        }
        let cipher = String(decoding: try reader.readSSHString(), as: UTF8.self)
        guard cipher == "none" else {
            throw AdapterError.keyParseFailed(reason: "encrypted OpenSSH keys are not supported")
        }
        _ = try reader.readSSHString() // kdfname
        _ = try reader.readSSHString() // kdfoptions
        let nkeys = try reader.readUInt32()
        guard nkeys == 1 else {
            throw AdapterError.keyParseFailed(reason: "expected exactly one key")
        }
        _ = try reader.readSSHString() // public key blob
        let section = try reader.readSSHString()
        var inner = AdapterASN1Reader(section)
        let checkA = try inner.readUInt32()
        let checkB = try inner.readUInt32()
        guard checkA == checkB else {
            throw AdapterError.keyParseFailed(reason: "checkint mismatch")
        }
        let keyType = String(decoding: try inner.readSSHString(), as: UTF8.self)
        guard keyType == "ssh-ed25519" else {
            throw AdapterError.keyParseFailed(reason: "unsupported key type \(keyType)")
        }
        _ = try inner.readSSHString() // public key (32 bytes)
        let secret = try inner.readSSHString()
        guard secret.count == 64 else {
            throw AdapterError.keyParseFailed(reason: "bad ed25519 secret length")
        }
        return try Curve25519.Signing.PrivateKey(rawRepresentation: Data(secret.prefix(32)))
    }

    /// PKCS#8: SEQUENCE { INTEGER 0,
    ///   SEQUENCE { OID 1.3.101.112, OCTET STRING (empty) },
    ///   OCTET STRING { OCTET STRING { 32-byte ed25519 secret } } }.
    private static func parsePKCS8Ed25519(_ der: Data) throws -> Curve25519.Signing.PrivateKey {
        var reader = AdapterASN1Reader(der)
        try reader.expectTag(0x30)
        _ = try reader.readLength()
        try reader.expectTag(0x02)
        let versionLen = try reader.readLength()
        _ = try reader.readBytes(versionLen)
        try reader.expectTag(0x30)
        let algoLen = try reader.readLength()
        let algoStart = reader.position
        reader.skip(algoLen)
        let algo = der[algoStart..<(algoStart + algoLen)]
        // OID 1.3.101.112 = ed25519.
        guard algo.contains([0x06, 0x03, 0x2b, 0x65, 0x70]) else {
            throw AdapterError.keyParseFailed(reason: "not an ed25519 (OID 1.3.101.112) PKCS#8 key")
        }
        try reader.expectTag(0x04)
        let outerOctetLen = try reader.readLength()
        let outerOctet = try reader.readBytes(outerOctetLen)
        var inner = AdapterASN1Reader(outerOctet)
        try inner.expectTag(0x04)
        let innerLen = try inner.readLength()
        let raw = try inner.readBytes(innerLen)
        guard raw.count == 32 else {
            throw AdapterError.keyParseFailed(reason: "ed25519 raw key must be 32 bytes")
        }
        return try Curve25519.Signing.PrivateKey(rawRepresentation: raw)
    }
}

// MARK: - Open channel record

/// A child channel opened by `openChannel`, plus the callbacks attached to
/// it. The child channel is only touched on the main channel's thread
/// (inbound) or via its own event loop (outbound), which is safe because
/// both run on the same `EmbeddedEventLoop`.
private final class OpenChannel: @unchecked Sendable {
    let childChannel: Channel
    let onData: @Sendable (SSHChannelDataKind, Data) -> Void
    let onExit: @Sendable (Int32) -> Void

    init(childChannel: Channel, onData: @escaping @Sendable (SSHChannelDataKind, Data) -> Void,
         onExit: @escaping @Sendable (Int32) -> Void) {
        self.childChannel = childChannel
        self.onData = onData
        self.onExit = onExit
    }
}

// MARK: - Pipeline observer

/// Placed before `NIOSSHHandler`. Captures fatal errors and channel close
/// so `openChannel` can surface the underlying handshake/auth failure.
private final class AdapterPipelineObserver: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    typealias InboundOut = ByteBuffer

    private let adapter: SSHChannelProviderAdapter

    init(_ adapter: SSHChannelProviderAdapter) {
        self.adapter = adapter
    }

    func channelInactive(context: ChannelHandlerContext) {
        self.adapter.stateLock.lock()
        if self.adapter.firstError == nil {
            self.adapter.firstError = SSHChannelProviderAdapter.AdapterError.notConnected
        }
        self.adapter.stateLock.unlock()
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        self.adapter.stateLock.lock()
        if self.adapter.firstError == nil { self.adapter.firstError = error }
        self.adapter.stateLock.unlock()
        context.fireErrorCaught(error)
    }
}

// MARK: - Subsystem channel handler

/// Handler attached to a session child channel. Sends the subsystem request
/// when the channel becomes active, forwards raw `SSHChannelData` to the
/// caller's `onData` callback (stdout/stderr/ext), and reports the exit
/// status (or -1 if the channel closed without one) via `onExit`.
private final class SubsystemChannelHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData
    typealias InboundOut = SSHChannelData

    private let subsystem: String
    private let onData: @Sendable (SSHChannelDataKind, Data) -> Void
    private let onExit: @Sendable (Int32) -> Void

    private let lock = NSLock()
    private var exitCode: Int32 = -1
    private var completed = false
    private var requestSent = false

    init(subsystem: String, onData: @escaping @Sendable (SSHChannelDataKind, Data) -> Void,
         onExit: @escaping @Sendable (Int32) -> Void) {
        self.subsystem = subsystem
        self.onData = onData
        self.onExit = onExit
    }

    func channelActive(context: ChannelHandlerContext) {
        self.lock.lock()
        let send = !self.requestSent
        if send { self.requestSent = true }
        self.lock.unlock()
        if send {
            let request = SSHChannelRequestEvent.SubsystemRequest(subsystem: self.subsystem, wantReply: false)
            context.triggerUserOutboundEvent(request)
        }
        context.fireChannelActive()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let channelData = self.unwrapInboundIn(data)
        guard case .byteBuffer(let bytes) = channelData.data else {
            context.fireChannelRead(data)
            return
        }
        let payload = Data(bytes.getBytes(at: bytes.readerIndex, length: bytes.readableBytes) ?? [])
        let kind: SSHChannelDataKind
        switch channelData.type {
        case .channel:
            kind = .stdout
        case .stdErr:
            kind = .stderr
        default:
            kind = .ext
        }
        self.onData(kind, payload)
        context.fireChannelRead(data)
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let exit = event as? SSHChannelRequestEvent.ExitStatus {
            self.lock.lock()
            self.exitCode = Int32(exit.exitStatus)
            self.lock.unlock()
        }
        context.fireUserInboundEventTriggered(event)
    }

    func channelInactive(context: ChannelHandlerContext) {
        self.complete()
        context.fireChannelInactive()
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        self.complete()
    }

    private func complete() {
        self.lock.lock()
        guard !self.completed else {
            self.lock.unlock()
            return
        }
        self.completed = true
        let code = self.exitCode
        self.lock.unlock()
        self.onExit(code)
    }
}

// MARK: - Exec channel handler

/// Handler attached to an exec child channel. Sends the exec request when
/// the channel becomes active, forwards raw `SSHChannelData` to the caller's
/// `onData` callback (stdout/stderr/ext), and reports the exit status (or -1
/// if the channel closed without one) via `onExit`. (Same shape as
/// `SubsystemChannelHandler`, but requests an exec command instead of a
/// subsystem.)
private final class ExecChannelHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData
    typealias InboundOut = SSHChannelData

    private let command: String
    private let onData: @Sendable (SSHChannelDataKind, Data) -> Void
    private let onExit: @Sendable (Int32) -> Void

    private let lock = NSLock()
    private var exitCode: Int32 = -1
    private var completed = false
    private var requestSent = false

    init(command: String, onData: @escaping @Sendable (SSHChannelDataKind, Data) -> Void,
         onExit: @escaping @Sendable (Int32) -> Void) {
        self.command = command
        self.onData = onData
        self.onExit = onExit
    }

    func channelActive(context: ChannelHandlerContext) {
        self.lock.lock()
        let send = !self.requestSent
        if send { self.requestSent = true }
        self.lock.unlock()
        if send {
            let request = SSHChannelRequestEvent.ExecRequest(command: self.command, wantReply: false)
            context.triggerUserOutboundEvent(request)
        }
        context.fireChannelActive()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let channelData = self.unwrapInboundIn(data)
        guard case .byteBuffer(let bytes) = channelData.data else {
            context.fireChannelRead(data)
            return
        }
        let payload = Data(bytes.getBytes(at: bytes.readerIndex, length: bytes.readableBytes) ?? [])
        let kind: SSHChannelDataKind
        switch channelData.type {
        case .channel:
            kind = .stdout
        case .stdErr:
            kind = .stderr
        default:
            kind = .ext
        }
        self.onData(kind, payload)
        context.fireChannelRead(data)
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let exit = event as? SSHChannelRequestEvent.ExitStatus {
            self.lock.lock()
            self.exitCode = Int32(exit.exitStatus)
            self.lock.unlock()
        }
        context.fireUserInboundEventTriggered(event)
    }

    func channelInactive(context: ChannelHandlerContext) {
        self.complete()
        context.fireChannelInactive()
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        self.complete()
    }

    private func complete() {
        self.lock.lock()
        guard !self.completed else {
            self.lock.unlock()
            return
        }
        self.completed = true
        let code = self.exitCode
        self.lock.unlock()
        self.onExit(code)
    }
}

// MARK: - Shell channel handler

/// Handler attached to a shell child channel. Requests a PTY and then an
/// interactive shell when the channel becomes active, forwards raw
/// `SSHChannelData` to `onData`, and reports the exit status (or -1 if the
/// channel closed without one) via `onExit`.
private final class ShellChannelHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData
    typealias InboundOut = SSHChannelData

    private let onData: @Sendable (SSHChannelDataKind, Data) -> Void
    private let onExit: @Sendable (Int32) -> Void

    private let lock = NSLock()
    private var exitCode: Int32 = -1
    private var completed = false
    private var requestSent = false

    init(onData: @escaping @Sendable (SSHChannelDataKind, Data) -> Void,
         onExit: @escaping @Sendable (Int32) -> Void) {
        self.onData = onData
        self.onExit = onExit
    }

    func channelActive(context: ChannelHandlerContext) {
        self.lock.lock()
        let send = !self.requestSent
        if send { self.requestSent = true }
        self.lock.unlock()
        if send {
            let pty = SSHChannelRequestEvent.PseudoTerminalRequest(
                wantReply: false,
                term: "xterm-256color",
                terminalCharacterWidth: 80,
                terminalRowHeight: 24,
                terminalPixelWidth: 0,
                terminalPixelHeight: 0,
                terminalModes: SSHTerminalModes([:])
            )
            context.triggerUserOutboundEvent(pty)
            context.triggerUserOutboundEvent(SSHChannelRequestEvent.ShellRequest(wantReply: false))
        }
        context.fireChannelActive()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let channelData = self.unwrapInboundIn(data)
        guard case .byteBuffer(let bytes) = channelData.data else {
            context.fireChannelRead(data)
            return
        }
        let payload = Data(bytes.getBytes(at: bytes.readerIndex, length: bytes.readableBytes) ?? [])
        let kind: SSHChannelDataKind
        switch channelData.type {
        case .channel:
            kind = .stdout
        case .stdErr:
            kind = .stderr
        default:
            kind = .ext
        }
        self.onData(kind, payload)
        context.fireChannelRead(data)
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let exit = event as? SSHChannelRequestEvent.ExitStatus {
            self.lock.lock()
            self.exitCode = Int32(exit.exitStatus)
            self.lock.unlock()
        }
        context.fireUserInboundEventTriggered(event)
    }

    func channelInactive(context: ChannelHandlerContext) {
        self.complete()
        context.fireChannelInactive()
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        self.complete()
    }

    private func complete() {
        self.lock.lock()
        guard !self.completed else {
            self.lock.unlock()
            return
        }
        self.completed = true
        let code = self.exitCode
        self.lock.unlock()
        self.onExit(code)
    }
}

// MARK: - Auth delegates

/// Offers public-key authentication with a single ed25519 key.
private final class AdapterPublicKeyAuthDelegate: NIOSSHClientUserAuthenticationDelegate {
    private let username: String
    private let privateKey: NIOSSHPrivateKey
    private let lock = NSLock()
    private var offered = false

    init(username: String, privateKey: NIOSSHPrivateKey) {
        self.username = username
        self.privateKey = privateKey
    }

    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        guard availableMethods.contains(.publicKey) else {
            nextChallengePromise.fail(SSHChannelProviderAdapter.AdapterError.authenticationFailed)
            return
        }
        self.lock.lock()
        let alreadyOffered = self.offered
        if !alreadyOffered { self.offered = true }
        self.lock.unlock()
        if alreadyOffered {
            // We only have one key; the server rejected it.
            nextChallengePromise.fail(SSHChannelProviderAdapter.AdapterError.authenticationFailed)
            return
        }
        let offer = NIOSSHUserAuthenticationOffer(
            username: self.username,
            serviceName: "ssh-connection",
            offer: .privateKey(.init(privateKey: self.privateKey))
        )
        nextChallengePromise.succeed(offer)
    }
}

/// Validates the server host key according to the adapter's policy.
private final class AdapterHostKeyDelegate: NIOSSHClientServerAuthenticationDelegate {
    private let policy: SSHChannelProviderAdapter.HostKeyPolicy
    private let lock = NSLock()
    private var trustedKey: NIOSSHPublicKey?

    init(policy: SSHChannelProviderAdapter.HostKeyPolicy) {
        self.policy = policy
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        self.lock.lock()
        let stored = self.trustedKey
        if self.trustedKey == nil { self.trustedKey = hostKey }
        self.lock.unlock()

        switch self.policy {
        case .reject:
            validationCompletePromise.fail(SSHChannelProviderAdapter.AdapterError.hostKeyRejected)
        case .trustOnFirstUse:
            if let stored, stored != hostKey {
                validationCompletePromise.fail(SSHChannelProviderAdapter.AdapterError.hostKeyChanged)
            } else {
                validationCompletePromise.succeed(())
            }
        }
    }
}

// MARK: - Serial executor

/// A lock-guarded FIFO of closures. `pump()` runs all queued closures in
/// order on the calling thread. This lets the transport's background read
/// thread and the async caller share one `EmbeddedChannel` (which is not
/// thread-safe) without data races. (Same design as the one in
/// SSHClient.swift, which is private.)
private final class ChannelProviderSerialExecutor: @unchecked Sendable {
    private let condition = NSCondition()
    private var queue: [() -> Void] = []
    private var started = false

    func queue(_ closure: @escaping () -> Void) {
        self.condition.lock()
        self.queue.append(closure)
        if !self.started {
            self.started = true
            let thread = Thread { [weak self] in self?.loop() }
            thread.name = "Cod3ToolSSH.channel"
            thread.start()
        }
        self.condition.signal()
        self.condition.unlock()
    }

    /// The dedicated channel thread: every queued closure runs here, in
    /// order, so the EmbeddedChannel and its EmbeddedEventLoop are only
    /// ever touched from this one thread.
    private func loop() {
        while true {
            self.condition.lock()
            while self.queue.isEmpty {
                self.condition.wait()
            }
            let closure = self.queue.removeFirst()
            self.condition.unlock()
            closure()
        }
    }

    /// Run a closure serialized with all other queued work, returning its
    /// result. The body must not call back into this executor.
    func run<T: Sendable>(_ body: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            self.queue {
                do {
                    continuation.resume(returning: try body())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

// MARK: - Minimal ASN.1 DER reader

/// Just enough DER parsing for PKCS#8 / OpenSSH ed25519 key files.
private struct AdapterASN1Reader {
    private let data: [UInt8]
    private var index: Int = 0

    init(_ data: Data) {
        self.data = [UInt8](data)
    }

    var position: Int { self.index }

    mutating func expectTag(_ tag: UInt8) throws {
        guard self.index < self.data.count, self.data[self.index] == tag else {
            throw SSHChannelProviderAdapter.AdapterError.keyParseFailed(reason: "unexpected ASN.1 tag")
        }
        self.index += 1
    }

    mutating func readLength() throws -> Int {
        guard self.index < self.data.count else {
            throw SSHChannelProviderAdapter.AdapterError.keyParseFailed(reason: "truncated ASN.1 length")
        }
        let first = self.data[self.index]
        self.index += 1
        if first & 0x80 == 0 {
            return Int(first)
        }
        let count = Int(first & 0x7F)
        guard count > 0, self.index + count <= self.data.count else {
            throw SSHChannelProviderAdapter.AdapterError.keyParseFailed(reason: "bad ASN.1 length")
        }
        var length = 0
        for i in 0..<count {
            length = (length << 8) | Int(self.data[self.index + i])
        }
        self.index += count
        return length
    }

    mutating func readBytes(_ count: Int) throws -> Data {
        guard count >= 0, self.index + count <= self.data.count else {
            throw SSHChannelProviderAdapter.AdapterError.keyParseFailed(reason: "truncated ASN.1 content")
        }
        defer { self.index += count }
        return Data(self.data[self.index..<(self.index + count)])
    }

    /// Read an SSH string (uint32 length + bytes).
    mutating func readSSHString() throws -> Data {
        let length = try readUInt32()
        return try readBytes(Int(length))
    }

    mutating func readUInt32() throws -> UInt32 {
        let bytes = try readBytes(4)
        return bytes.reduce(0) { ($0 << 8) | UInt32($1) }
    }

    mutating func skip(_ count: Int) {
        self.index += count
    }
}
