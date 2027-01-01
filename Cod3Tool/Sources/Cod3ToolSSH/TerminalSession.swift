//
//  TerminalSession.swift
//  Cod3ToolSSH
//
//  Spike 3 (Terminal): an interactive SSH shell session for the integrated
//  terminal feature.
//
//  Unlike `SSHClient` (exec commands) and `SSHChannelProviderAdapter`
//  (raw subsystem channels for SFTP), this class opens its OWN SSH
//  connection (separate `Transport`, separate NIOSSH session) and requests
//  an interactive shell on a session channel:
//
//  - The shell request is `SSHChannelRequestEvent.Shell` (NOT Subsystem,
//    NOT Exec), so the remote side allocates a real PTY and the user gets
//    an interactive login shell.
//  - Shell stdout/stderr bytes are forwarded to `onOutput` as they arrive;
//    user input is written back with `write(_:)`.
//  - `resize(cols:rows:)` sends a window-change request so the remote PTY
//    (and any TUI running in it) reflows.
//  - `onReady` fires once the shell request has been sent and the channel
//    is active; `onExit` fires with the remote exit status (or -1) when
//    the shell ends.
//
//  Design notes (mirrors the bridging verified in SSHClient.swift and
//  ChannelProvider.swift):
//  - `EmbeddedChannel` (and its `EmbeddedEventLoop`) is not thread-safe.
//    The transport's read loop may call `onChunk` from a background thread,
//    while `connect()`/`write()`/`resize()` run on the calling task, so
//    ALL channel access is serialized through a lock-guarded closure queue
//    (`SerialExecutor`) drained by `pump()` on the calling thread.
//  - `EmbeddedChannel(handler:)` registers and fires `channelActive` for
//    the MAIN channel as soon as the handler is added; `channelActive`
//    therefore does NOT mean "auth complete". Calling
//    `NIOSSHHandler.createChannel` before user auth finishes is safe:
//    NIOSSH queues the channel request internally and creates the child
//    channel once auth succeeds. If the handshake fails, the pending
//    channel promise fails and the stored connection error is thrown.
//  - The child channel's inbound handler (`ShellChannelHandler`) sends the
//    shell request on `channelActive`, forwards `SSHChannelData`
//    (stdout/stderr/ext) to `onOutput`, and captures
//    `SSHChannelRequestEvent.ExitStatus` for `onExit`.
//  - The ed25519 PEM key parser is private to this file (copied from
//    ChannelProvider.swift / SSHClient.swift, which keep theirs private).

import Foundation
import NIOCore
import NIOEmbedded
import NIOSSH
import Crypto
import Cod3ToolCore

// MARK: - TerminalSession

/// An interactive SSH shell session over an arbitrary byte-stream
/// `Transport`.
///
/// Usage:
/// ```swift
/// let session = try TerminalSession(transport: transport, credentials: credentials)
/// session.onOutput = { data in terminal.write(data) }
/// session.onReady = { Task { @MainActor in terminal.show() } }
/// session.onExit = { code in print("shell exited \(code)") }
/// try await session.connect()
/// try await session.write("ls\n".data(using: .utf8)!)
/// try await session.resize(cols: 80, rows: 24)
/// await session.disconnect()
/// ```
public final class TerminalSession: @unchecked Sendable {
    /// Errors surfaced by the session.
    public enum SessionError: Error, Sendable {
        case notConnected
        case alreadyClosed
        case channelClosed
        case channelOpenFailed
        case keyParseFailed(reason: String)
        case hostKeyRejected
        case hostKeyChanged
        case authenticationFailed
        case shellRequestTimeout
    }

    /// How to validate the server host key during the handshake.
    public enum HostKeyPolicy: Sendable {
        /// Remember the first host key we see and require the same key on
        /// subsequent connections (in-memory for this instance).
        case trustOnFirstUse
        /// Never trust any host key; the handshake always fails.
        case reject
    }

    /// Called with shell stdout/stderr data as it arrives. The data is a
    /// single chunk; callers should append it to their own buffer. May be
    /// called from a background thread.
    public var onOutput: ((Data) -> Void)?

    /// Called once when the remote shell exits, with its exit status
    /// (or -1 if the channel closed without an exit-status message). May
    /// be called from a background thread.
    public var onExit: ((Int32) -> Void)?

    /// Called once when the shell is ready: the SSH connection is
    /// established, the session channel is open, and the shell request has
    /// been sent. May be called from a background thread.
    public var onReady: (() -> Void)?

    private var transport: Transport
    private let username: String
    private let privateKey: NIOSSHPrivateKey
    private let hostKeyPolicy: HostKeyPolicy

    private let executor = TerminalSerialExecutor()
    let stateLock = NSLock()
    private var channel: EmbeddedChannel?
    private var sendChain: Task<Void, Never>?
    private var childChannel: Channel?
    private var closed = false
    var firstError: Error?

    /// Create a session. The transport is not connected yet; call
    /// `connect()`.
    ///
    /// - Parameters:
    ///   - transport: The byte-stream transport (e.g. an FRP relay
    ///     connection) that carries the SSH bytes.
    ///   - credentials: Username plus ed25519 private key (PEM).
    ///   - hostKeyPolicy: How to validate the server host key. Defaults to
    ///     trust-on-first-use.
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

    // MARK: Connection

    /// Establish the transport connection, start the SSH handshake, and
    /// open an interactive shell session channel.
    ///
    /// The handshake (version exchange, KEX, user auth) proceeds as bytes
    /// flow through the transport; it is not observed directly. The shell
    /// channel request is queued by NIOSSH and created once auth succeeds.
    /// `onReady` is invoked when the shell channel becomes active and the
    /// shell request has been sent. If the handshake fails, the stored
    /// connection error is thrown.
    public func connect() async throws {
        self.stateLock.lock()
        let existingChannel = self.channel
        self.stateLock.unlock()
        if existingChannel != nil { return }

        let readyFuture: EventLoopFuture<Void> = try await executor.run { () -> EventLoopFuture<Void> in
            if let existing = self.channel {
                return existing.eventLoop.makeSucceededFuture(())
            }
            guard !self.closed else { throw SessionError.alreadyClosed }

            let ssh = NIOSSHHandler(
                role: .client(
                    SSHClientConfiguration(
                        userAuthDelegate: TerminalPublicKeyAuthDelegate(
                            username: self.username,
                            privateKey: self.privateKey
                        ),
                        serverAuthDelegate: TerminalHostKeyDelegate(policy: self.hostKeyPolicy)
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
                    self.firstError = SessionError.notConnected
                }
                self.stateLock.unlock()
            }
            self.channel = channel

            // Open the session channel with the shell handler. NIOSSH
            // queues this until auth completes.
            let readyPromise = channel.eventLoop.makePromise(of: Void.self)
            let handler = ShellChannelHandler(
                onOutput: { [weak self] data in self?.onOutput?(data) },
                onExit: { [weak self] code in self?.onExit?(code) },
                onReady: {
                    readyPromise.succeed(())
                    self.onReady?()
                }
            )

            let sshPromise = channel.eventLoop.makePromise(of: Channel.self)
            self.sshHandler(channel).createChannel(sshPromise) { childChannel, channelType in
                guard channelType == .session else {
                    readyPromise.fail(SessionError.channelOpenFailed)
                    return channel.eventLoop.makeFailedFuture(SessionError.channelOpenFailed)
                }
                return childChannel.eventLoop.makeCompletedFuture {
                    let sync = childChannel.pipeline.syncOperations
                    try sync.addHandler(handler)
                }
            }
            sshPromise.futureResult.assumeIsolatedUnsafeUnchecked().whenSuccess { childChannel in
                self.stateLock.lock()
                self.childChannel = childChannel
                self.stateLock.unlock()
            }
            sshPromise.futureResult.assumeIsolatedUnsafeUnchecked().whenFailure { error in
                self.stateLock.lock()
                let connectionError = self.firstError
                self.stateLock.unlock()
                readyPromise.fail(connectionError ?? error)
            }
            // If the main channel dies before the shell channel opens,
            // fail the ready promise so connect() does not hang.
            channel.closeFuture.whenComplete { _ in
                readyPromise.fail(SessionError.notConnected)
            }

            return readyPromise.futureResult
        }

        // Wire the transport BEFORE awaiting readiness: inbound chunks must
        // be able to flow into the channel as soon as the transport starts
        // delivering bytes (the handshake proceeds as bytes flow).
        transport.onChunk = { [weak self] chunk in
            self?.feed(chunk)
        }
        try await transport.connect()
        self.pump()

        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                self.executor.queue {
                    readyFuture.assumeIsolatedUnsafeUnchecked().whenComplete { result in
                        continuation.resume(with: result)
                    }
                }
                self.pump()
            }
        } catch {
            self.stateLock.lock()
            let connectionError = self.firstError
            self.stateLock.unlock()
            // The transport is already connected; tear it down since the
            // shell could not be established.
            await self.disconnect()
            throw connectionError ?? error
        }
    }

    // MARK: Shell I/O

    /// Send user input (keystrokes, typed text) to the shell.
    public func write(_ data: Data) async throws {
        let childChannel = self.childChannel
        guard let childChannel else { throw SessionError.notConnected }
        self.executor.queue {
            var buffer = childChannel.allocator.buffer(capacity: data.count)
            buffer.writeBytes(data)
            let payload = SSHChannelData(type: .channel, data: .byteBuffer(buffer))
            childChannel.writeAndFlush(NIOAny(payload), promise: nil)
        }
        self.pump()
    }

    /// Resize the remote PTY. The remote shell (and any TUI running in
    /// it) will reflow to the new size.
    public func resize(cols: UInt16, rows: UInt16) async throws {
        let childChannel = self.childChannel
        guard let childChannel else { throw SessionError.notConnected }
        let request = SSHChannelRequestEvent.WindowChangeRequest(
            terminalCharacterWidth: Int(cols),
            terminalRowHeight: Int(rows),
            terminalPixelWidth: 0,
            terminalPixelHeight: 0
        )
        self.executor.queue {
            _ = childChannel.triggerUserOutboundEvent(request)
        }
        self.pump()
    }

    /// Close the shell channel, the SSH connection, and the transport.
    /// Safe to call multiple times.
    public func disconnect() async {
        try? await executor.run {
            self.stateLock.lock()
            let wasClosed = self.closed
            self.closed = true
            let child = self.childChannel
            self.childChannel = nil
            self.stateLock.unlock()
            guard !wasClosed else { return }
            // Close the child (shell) channel first so the remote shell
            // gets a clean channel close, then the main channel.
            if let child {
                child.close(promise: nil)
            }
            if let channel = self.channel {
                try? channel.finish()
                self.channel = nil
            }
        }
        await transport.close()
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
    /// (Same logic as `SSHClient.parseEd25519Key` and
    /// `SSHChannelProviderAdapter.parseEd25519Key`, both private.)
    static func parseEd25519Key(pem: String) throws -> NIOSSHPrivateKey {
        let base64 = try extractPEMBase64(pem: pem)
        guard let der = Data(base64Encoded: base64) else {
            throw SessionError.keyParseFailed(reason: "invalid base64 in PEM body")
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
            throw SessionError.keyParseFailed(reason: "no PEM block found")
        }
        let body = lines[(begin + 1)..<end].joined()
        guard !body.isEmpty else {
            throw SessionError.keyParseFailed(reason: "empty PEM body")
        }
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=")
        guard Set(body).isSubset(of: allowed) else {
            throw SessionError.keyParseFailed(reason: "invalid base64 characters")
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
        var reader = TerminalASN1Reader(der)
        let magic = try reader.readBytes(15)
        guard magic == Data([0x6f, 0x70, 0x65, 0x6e, 0x73, 0x73, 0x68, 0x2d,
                             0x6b, 0x65, 0x79, 0x2d, 0x76, 0x31, 0x00]) else {
            throw SessionError.keyParseFailed(reason: "not an OpenSSH private key")
        }
        let cipher = String(decoding: try reader.readSSHString(), as: UTF8.self)
        guard cipher == "none" else {
            throw SessionError.keyParseFailed(reason: "encrypted OpenSSH keys are not supported")
        }
        _ = try reader.readSSHString() // kdfname
        _ = try reader.readSSHString() // kdfoptions
        let nkeys = try reader.readUInt32()
        guard nkeys == 1 else {
            throw SessionError.keyParseFailed(reason: "expected exactly one key")
        }
        _ = try reader.readSSHString() // public key blob
        let section = try reader.readSSHString()
        var inner = TerminalASN1Reader(section)
        let checkA = try inner.readUInt32()
        let checkB = try inner.readUInt32()
        guard checkA == checkB else {
            throw SessionError.keyParseFailed(reason: "checkint mismatch")
        }
        let keyType = String(decoding: try inner.readSSHString(), as: UTF8.self)
        guard keyType == "ssh-ed25519" else {
            throw SessionError.keyParseFailed(reason: "unsupported key type \(keyType)")
        }
        _ = try inner.readSSHString() // public key (32 bytes)
        let secret = try inner.readSSHString()
        guard secret.count == 64 else {
            throw SessionError.keyParseFailed(reason: "bad ed25519 secret length")
        }
        return try Curve25519.Signing.PrivateKey(rawRepresentation: Data(secret.prefix(32)))
    }

    /// PKCS#8: SEQUENCE { INTEGER 0,
    ///   SEQUENCE { OID 1.3.101.112, OCTET STRING (empty) },
    ///   OCTET STRING { OCTET STRING { 32-byte ed25519 secret } } }.
    private static func parsePKCS8Ed25519(_ der: Data) throws -> Curve25519.Signing.PrivateKey {
        var reader = TerminalASN1Reader(der)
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
            throw SessionError.keyParseFailed(reason: "not an ed25519 (OID 1.3.101.112) PKCS#8 key")
        }
        try reader.expectTag(0x04)
        let outerOctetLen = try reader.readLength()
        let outerOctet = try reader.readBytes(outerOctetLen)
        var inner = TerminalASN1Reader(outerOctet)
        try inner.expectTag(0x04)
        let innerLen = try inner.readLength()
        let raw = try inner.readBytes(innerLen)
        guard raw.count == 32 else {
            throw SessionError.keyParseFailed(reason: "ed25519 raw key must be 32 bytes")
        }
        return try Curve25519.Signing.PrivateKey(rawRepresentation: raw)
    }
}

// MARK: - Pipeline observer

/// Placed before `NIOSSHHandler`. Captures fatal errors and channel close
/// so `connect()` can surface the underlying handshake/auth failure.
private final class TerminalPipelineObserver: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    typealias InboundOut = ByteBuffer

    private let session: TerminalSession

    init(_ session: TerminalSession) {
        self.session = session
    }

    func channelInactive(context: ChannelHandlerContext) {
        self.session.stateLock.lock()
        if self.session.firstError == nil {
            self.session.firstError = TerminalSession.SessionError.notConnected
        }
        self.session.stateLock.unlock()
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        self.session.stateLock.lock()
        if self.session.firstError == nil { self.session.firstError = error }
        self.session.stateLock.unlock()
        context.fireErrorCaught(error)
    }
}

// MARK: - Shell channel handler

/// Handler attached to the session child channel. Sends the interactive
/// shell request (`SSHChannelRequestEvent.Shell`, NOT Subsystem, NOT Exec)
/// when the channel becomes active, forwards raw `SSHChannelData` to the
/// caller's `onOutput` callback (stdout/stderr/ext), reports the exit
/// status (or -1 if the channel closed without one) via `onExit`, and
/// signals readiness via `onReady` once the shell request has been sent.
private final class ShellChannelHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData
    typealias InboundOut = SSHChannelData

    private let onOutput: @Sendable (Data) -> Void
    private let onExit: @Sendable (Int32) -> Void
    private let onReady: @Sendable () -> Void

    private let lock = NSLock()
    private var exitCode: Int32 = -1
    private var completed = false
    private var requestSent = false
    private var readyFired = false

    init(
        onOutput: @escaping @Sendable (Data) -> Void,
        onExit: @escaping @Sendable (Int32) -> Void,
        onReady: @escaping @Sendable () -> Void
    ) {
        self.onOutput = onOutput
        self.onExit = onExit
        self.onReady = onReady
    }

    func channelActive(context: ChannelHandlerContext) {
        self.lock.lock()
        let send = !self.requestSent
        if send { self.requestSent = true }
        let fireReady = !self.readyFired
        if fireReady { self.readyFired = true }
        self.lock.unlock()
        if send {
            // Request a PTY, then an interactive shell. Not a
            // subsystem, not an exec.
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
        if fireReady {
            self.onReady()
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
        // Forward everything (stdout, stderr, ext) to the terminal; the
        // terminal treats them the same way.
        self.onOutput(payload)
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
private final class TerminalPublicKeyAuthDelegate: NIOSSHClientUserAuthenticationDelegate {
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
            nextChallengePromise.fail(TerminalSession.SessionError.authenticationFailed)
            return
        }
        self.lock.lock()
        let alreadyOffered = self.offered
        if !alreadyOffered { self.offered = true }
        self.lock.unlock()
        if alreadyOffered {
            // We only have one key; the server rejected it.
            nextChallengePromise.fail(TerminalSession.SessionError.authenticationFailed)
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

/// Validates the server host key according to the session's policy.
private final class TerminalHostKeyDelegate: NIOSSHClientServerAuthenticationDelegate {
    private let policy: TerminalSession.HostKeyPolicy
    private let lock = NSLock()
    private var trustedKey: NIOSSHPublicKey?

    init(policy: TerminalSession.HostKeyPolicy) {
        self.policy = policy
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        self.lock.lock()
        let stored = self.trustedKey
        if self.trustedKey == nil { self.trustedKey = hostKey }
        self.lock.unlock()

        switch self.policy {
        case .reject:
            validationCompletePromise.fail(TerminalSession.SessionError.hostKeyRejected)
        case .trustOnFirstUse:
            if let stored, stored != hostKey {
                validationCompletePromise.fail(TerminalSession.SessionError.hostKeyChanged)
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
/// SSHClient.swift and ChannelProvider.swift, both private.)
private final class TerminalSerialExecutor: @unchecked Sendable {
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
    func run<T>(_ body: @escaping () throws -> T) async throws -> T {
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
/// (Same logic as the reader in ChannelProvider.swift / SSHClient.swift.)
private struct TerminalASN1Reader {
    private let data: [UInt8]
    private var index: Int = 0

    init(_ data: Data) {
        self.data = [UInt8](data)
    }

    var position: Int { self.index }

    mutating func expectTag(_ tag: UInt8) throws {
        guard self.index < self.data.count, self.data[self.index] == tag else {
            throw TerminalSession.SessionError.keyParseFailed(reason: "unexpected ASN.1 tag")
        }
        self.index += 1
    }

    mutating func readLength() throws -> Int {
        guard self.index < self.data.count else {
            throw TerminalSession.SessionError.keyParseFailed(reason: "truncated ASN.1 length")
        }
        let first = self.data[self.index]
        self.index += 1
        if first & 0x80 == 0 {
            return Int(first)
        }
        let count = Int(first & 0x7F)
        guard count > 0, self.index + count <= self.data.count else {
            throw TerminalSession.SessionError.keyParseFailed(reason: "bad ASN.1 length")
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
            throw TerminalSession.SessionError.keyParseFailed(reason: "truncated ASN.1 content")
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
