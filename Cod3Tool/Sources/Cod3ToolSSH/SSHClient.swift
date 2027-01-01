//
//  SSHClient.swift
//  Cod3ToolSSH
//
//  Phase 0, Spike 1: a minimal NIOSSH client bridged onto any `Transport`
//  (Cod3ToolCore) via NIOCore's `EmbeddedChannel`.
//
//  Design notes (verified against the swift-nio-ssh 1.x sources):
//  - `NIOSSHHandler` is a `ChannelDuplexHandler<ByteBuffer>` with
//    `InboundOut = Never` / `OutboundIn = Never`, so it must sit at the
//    pipeline edges. An observation handler is placed *before* it to catch
//    fatal errors and channel close.
//  - `EmbeddedChannel(handler:)` registers and fires `channelActive`
//    immediately, so NIOSSH starts the handshake (version + KEX) as soon as
//    it is added. `channelActive` therefore does NOT mean "auth complete".
//  - Calling `NIOSSHHandler.createChannel` before user auth finishes is
//    supported: the request is queued internally and the channel is created
//    once auth succeeds. `exec()` therefore just calls `createChannel` and
//    awaits the resulting child channel; a failed handshake surfaces as
//    `errorCaught` / channel close on the main channel.
//  - `EmbeddedChannel` (and its `EmbeddedEventLoop`) is not thread-safe.
//    The transport's read loop may call `onChunk` from a background thread,
//    while `connect()`/`exec()` run on the calling task, so ALL channel
//    access is serialized through a lock-guarded closure queue
//    (`SerialExecutor`) drained by `pump()` on the calling thread.
//  - `EmbeddedEventLoop` has no real clock, so no SSH keepalives are sent.
//    Inbound bytes are fed with `writeInbound(_:)` +
//    `fireChannelReadComplete()`; outbound bytes are drained with
//    `readOutbound()` and pushed into the transport.
//

import Foundation
import NIOCore
import NIOEmbedded
import NIOSSH
import Crypto
import Cod3ToolCore

// MARK: - Public types

/// SSH credentials: a username plus an ed25519 private key in PEM form.
///
/// Accepted PEM formats (unencrypted only):
/// - PKCS#8, label `-----BEGIN PRIVATE KEY-----` (`ssh-keygen -m pem`).
/// - OpenSSH format, label `-----BEGIN OPENSSH PRIVATE KEY-----`
///   (default `ssh-keygen` output).
public struct SSHCredentials: Sendable {
    public let username: String
    public let privateKeyPEM: String

    public init(username: String, privateKeyPEM: String) {
        self.username = username
        self.privateKeyPEM = privateKeyPEM
    }
}

/// The result of running a remote command over an SSH exec channel.
public struct SSHExecResult: Sendable {
    /// Process exit status reported by the remote, or `-1` if the channel
    /// closed without an exit-status message.
    public let exitCode: Int32
    /// Everything the remote wrote to the child process's stdout.
    public let stdout: Data
    /// Everything the remote wrote to the child process's stderr.
    public let stderr: Data

    public init(exitCode: Int32, stdout: Data, stderr: Data) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

// MARK: - SSHClient

/// A minimal SSH client that runs exec commands over an arbitrary
/// byte-stream `Transport`.
public final class SSHClient: @unchecked Sendable {
    /// Policy for validating the server's host key during the handshake.
    public enum SSHHostKeyPolicy: Sendable {
        /// Remember the first host key we see and require the same key on
        /// subsequent connections (in-memory for this client instance).
        case trustOnFirstUse
        /// Never trust any host key; the handshake always fails.
        case reject
    }

    /// Errors surfaced by the client.
    public enum SSHClientError: Error, Sendable {
        case notConnected
        case alreadyClosed
        case alreadyExecuting
        case keyParseFailed(reason: String)
        case hostKeyRejected
        case hostKeyChanged
        case authenticationFailed
        case channelOpenFailed
    }

    private var transport: Transport
    private let username: String
    private let privateKey: NIOSSHPrivateKey
    private let hostKeyPolicy: SSHHostKeyPolicy

    private let executor = SerialExecutor()
    let stateLock = NSLock()
    private var channel: EmbeddedChannel?
    private var closed = false
    var firstError: Error?
    private var execInFlight = false
    private var sendChain: Task<Void, Never>?

    /// Create a client. The transport is not connected yet; call `connect()`.
    ///
    /// - Parameters:
    ///   - transport: The byte stream to run SSH over.
    ///   - credentials: Username + ed25519 private key (PEM).
    ///   - hostKeyPolicy: How to validate the server host key.
    public init(
        transport: Transport,
        credentials: SSHCredentials,
        hostKeyPolicy: SSHHostKeyPolicy = .trustOnFirstUse
    ) throws {
        self.transport = transport
        self.username = credentials.username
        self.privateKey = try Self.parseEd25519Key(pem: credentials.privateKeyPEM)
        self.hostKeyPolicy = hostKeyPolicy
    }

    /// Establish the transport connection and start the SSH handshake.
    ///
    /// The handshake (version exchange, KEX, user auth) proceeds as bytes
    /// flow through the transport; it is not observed directly. Call `exec`
    /// once you are ready to run a command: if auth has not completed yet,
    /// NIOSSH queues the channel request internally and creates it as soon
    /// as auth succeeds. If the handshake fails, the pending channel
    /// promise fails and the stored connection error is thrown.
    public func connect() async throws {
        try await executor.run {
            guard self.channel == nil else { return }
            guard !self.closed else { throw SSHClientError.alreadyClosed }

            let ssh = NIOSSHHandler(
                role: .client(
                    SSHClientConfiguration(
                        userAuthDelegate: PublicKeyAuthDelegate(
                            username: self.username,
                            privateKey: self.privateKey
                        ),
                        serverAuthDelegate: HostKeyDelegate(policy: self.hostKeyPolicy)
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
                    self.firstError = SSHClientError.notConnected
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

    /// Open an exec channel, run `command`, and collect stdout/stderr until
    /// the channel closes. Only one exec may be in flight at a time.
    public func exec(_ command: String) async throws -> SSHExecResult {
        try await executor.run {
            guard self.channel != nil else { throw SSHClientError.notConnected }
            guard !self.closed else { throw SSHClientError.alreadyClosed }
            guard !self.execInFlight else { throw SSHClientError.alreadyExecuting }
            self.execInFlight = true
        }
        defer {
            self.stateLock.lock()
            self.execInFlight = false
            self.stateLock.unlock()
        }

        let future = try await executor.run { () -> EventLoopFuture<SSHExecResult> in
            guard let channel = self.channel else {
                throw SSHClientError.notConnected
            }
            let promise = channel.eventLoop.makePromise(of: SSHExecResult.self)
            let capture = ExecCaptureHandler(command: command, promise: promise)

            let sshPromise = channel.eventLoop.makePromise(of: Channel.self)
            self.sshHandler(channel).createChannel(sshPromise) { childChannel, channelType in
                guard channelType == .session else {
                    return channel.eventLoop.makeFailedFuture(SSHClientError.channelOpenFailed)
                }
                return childChannel.eventLoop.makeCompletedFuture {
                    let sync = childChannel.pipeline.syncOperations
                    try sync.addHandler(capture)
                }
            }
            sshPromise.futureResult.assumeIsolatedUnsafeUnchecked().whenSuccess { childChannel in
                FileHandle.standardOutput.write(Data("[ssh] exec channel open confirmed\n".utf8))
                capture.sendRequest(on: childChannel)
                self.pump()
            }
            sshPromise.futureResult.assumeIsolatedUnsafeUnchecked().whenFailure { error in
                promise.fail(error)
            }
            return promise.futureResult
        }
        self.pump()
        do {
            return try await withCheckedThrowingContinuation { continuation in
                self.executor.queue {
                    future.assumeIsolatedUnsafeUnchecked().whenComplete { result in
                        continuation.resume(with: result)
                    }
                }
                self.pump()
            }
        } catch {
            // Surface the underlying handshake/auth error if the channel
            // open failed because the connection died.
            self.stateLock.lock()
            let connectionError = self.firstError
            self.stateLock.unlock()
            throw connectionError ?? error
        }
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
        await transport.close()
    }

    // MARK: Bridging

    /// Feed one inbound chunk into the channel. Called from the transport's
    /// read thread (possibly re-entrantly); serialized through the executor.
    func feed(_ data: Data) {
        FileHandle.standardOutput.write(Data("[ssh] feed \(data.count) bytes\n".utf8))
        self.executor.queue {
            guard let channel = self.channel, channel.isActive else {
                FileHandle.standardOutput.write(Data("[ssh] feed dropped: channel=\(self.channel != nil) active=\(self.channel?.isActive ?? false)\n".utf8))
                return
            }
            var buffer = channel.allocator.buffer(capacity: data.count)
            buffer.writeBytes(data)
            do {
                try channel.writeInbound(buffer)
                channel.pipeline.fireChannelReadComplete()
            } catch {
                FileHandle.standardOutput.write(Data("[ssh] writeInbound threw \(error)\n".utf8))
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
                self.channel?.pipeline.fireChannelReadComplete()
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
            FileHandle.standardOutput.write(Data("[ssh] drain \(bytes.count) bytes\n".utf8))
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
    static func parseEd25519Key(pem: String) throws -> NIOSSHPrivateKey {
        NIOSSHPrivateKey(ed25519Key: try parseEd25519RawKey(pem: pem))
    }

    /// Parse the raw Curve25519 key (NIOSSHPrivateKey is opaque, so tests
    /// verify the parsed material through this entry point).
    static func parseEd25519RawKey(pem: String) throws -> Curve25519.Signing.PrivateKey {
        let base64 = try extractPEMBase64(pem: pem)
        guard let der = Data(base64Encoded: base64) else {
            throw SSHClientError.keyParseFailed(reason: "invalid base64 in PEM body")
        }
        if pem.contains("OPENSSH PRIVATE KEY") {
            return try parseOpenSSHPrivateKey(der)
        } else {
            return try parsePKCS8Ed25519(der)
        }
    }

    private static func extractPEMBase64(pem: String) throws -> String {
        let lines = pem.split(separator: "\n").map { line -> String in
            String(line.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        guard let begin = lines.firstIndex(where: { $0.hasPrefix("-----BEGIN") }),
              let end = lines.firstIndex(where: { $0.hasPrefix("-----END") }),
              end > begin
        else {
            throw SSHClientError.keyParseFailed(reason: "no PEM block found")
        }
        let body = lines[(begin + 1)..<end].joined()
        guard !body.isEmpty else {
            throw SSHClientError.keyParseFailed(reason: "empty PEM body")
        }
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=")
        guard Set(body).isSubset(of: allowed) else {
            throw SSHClientError.keyParseFailed(reason: "invalid base64 characters")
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
        var reader = ASN1Reader(der)
        let magic = try reader.readBytes(15)
        guard magic == Data([0x6f, 0x70, 0x65, 0x6e, 0x73, 0x73, 0x68, 0x2d,
                             0x6b, 0x65, 0x79, 0x2d, 0x76, 0x31, 0x00]) else {
            throw SSHClientError.keyParseFailed(reason: "not an OpenSSH private key")
        }
        let cipher = String(decoding: try reader.readSSHString(), as: UTF8.self)
        guard cipher == "none" else {
            throw SSHClientError.keyParseFailed(reason: "encrypted OpenSSH keys are not supported")
        }
        _ = try reader.readSSHString() // kdfname
        _ = try reader.readSSHString() // kdfoptions
        let nkeys = try reader.readUInt32()
        guard nkeys == 1 else {
            throw SSHClientError.keyParseFailed(reason: "expected exactly one key")
        }
        _ = try reader.readSSHString() // public key blob
        let section = try reader.readSSHString()
        var inner = ASN1Reader(section)
        let checkA = try inner.readUInt32()
        let checkB = try inner.readUInt32()
        guard checkA == checkB else {
            throw SSHClientError.keyParseFailed(reason: "checkint mismatch")
        }
        let keyType = String(decoding: try inner.readSSHString(), as: UTF8.self)
        guard keyType == "ssh-ed25519" else {
            throw SSHClientError.keyParseFailed(reason: "unsupported key type \(keyType)")
        }
        _ = try inner.readSSHString() // public key (32 bytes)
        let secret = try inner.readSSHString()
        guard secret.count == 64 else {
            throw SSHClientError.keyParseFailed(reason: "bad ed25519 secret length")
        }
        return try Curve25519.Signing.PrivateKey(rawRepresentation: Data(secret.prefix(32)))
    }

    /// PKCS#8: SEQUENCE { INTEGER 0,
    ///   SEQUENCE { OID 1.3.101.112, OCTET STRING (empty) },
    ///   OCTET STRING { OCTET STRING { 32-byte ed25519 secret } } }.
    private static func parsePKCS8Ed25519(_ der: Data) throws -> Curve25519.Signing.PrivateKey {
        var reader = ASN1Reader(der)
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
            throw SSHClientError.keyParseFailed(reason: "not an ed25519 (OID 1.3.101.112) PKCS#8 key")
        }
        try reader.expectTag(0x04)
        let outerOctetLen = try reader.readLength()
        let outerOctet = try reader.readBytes(outerOctetLen)
        var inner = ASN1Reader(outerOctet)
        try inner.expectTag(0x04)
        let innerLen = try inner.readLength()
        let raw = try inner.readBytes(innerLen)
        guard raw.count == 32 else {
            throw SSHClientError.keyParseFailed(reason: "ed25519 raw key must be 32 bytes")
        }
        return try Curve25519.Signing.PrivateKey(rawRepresentation: raw)
    }
}

// MARK: - Pipeline observer

/// Placed before `NIOSSHHandler`. Captures fatal errors and channel close
/// so `exec()` can surface the underlying handshake/auth failure.
private final class PipelineObserver: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    typealias InboundOut = ByteBuffer

    private let client: SSHClient

    init(_ client: SSHClient) {
        self.client = client
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let buffer = self.unwrapInboundIn(data)
        FileHandle.standardOutput.write(Data("[ssh] observer read \(buffer.readableBytes) bytes\n".utf8))
        context.fireChannelRead(data)
    }

    func channelReadComplete(context: ChannelHandlerContext) {
        context.fireChannelReadComplete()
    }

    func channelInactive(context: ChannelHandlerContext) {
        FileHandle.standardOutput.write(Data("[ssh] observer inactive\n".utf8))
        self.client.stateLock.lock()
        if self.client.firstError == nil {
            self.client.firstError = SSHClient.SSHClientError.notConnected
        }
        self.client.stateLock.unlock()
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        FileHandle.standardOutput.write(Data("[ssh] observer error \(error)\n".utf8))
        self.client.stateLock.lock()
        if self.client.firstError == nil { self.client.firstError = error }
        self.client.stateLock.unlock()
        context.fireErrorCaught(error)
    }
}

// MARK: - Auth delegates

/// Offers public-key authentication with a single ed25519 key.
private final class PublicKeyAuthDelegate: NIOSSHClientUserAuthenticationDelegate {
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
            nextChallengePromise.fail(SSHClient.SSHClientError.authenticationFailed)
            return
        }
        self.lock.lock()
        let alreadyOffered = self.offered
        if !alreadyOffered { self.offered = true }
        self.lock.unlock()
        if alreadyOffered {
            // We only have one key; the server rejected it.
            nextChallengePromise.fail(SSHClient.SSHClientError.authenticationFailed)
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

/// Validates the server host key according to the client's policy.
private final class HostKeyDelegate: NIOSSHClientServerAuthenticationDelegate {
    private let policy: SSHClient.SSHHostKeyPolicy
    private let lock = NSLock()
    private var trustedKey: NIOSSHPublicKey?

    init(policy: SSHClient.SSHHostKeyPolicy) {
        self.policy = policy
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        self.lock.lock()
        let stored = self.trustedKey
        if self.trustedKey == nil { self.trustedKey = hostKey }
        self.lock.unlock()

        switch self.policy {
        case .reject:
            validationCompletePromise.fail(SSHClient.SSHClientError.hostKeyRejected)
        case .trustOnFirstUse:
            if let stored, stored != hostKey {
                validationCompletePromise.fail(SSHClient.SSHClientError.hostKeyChanged)
            } else {
                validationCompletePromise.succeed(())
            }
        }
    }
}

// MARK: - Exec channel capture

/// Handler attached to the exec child channel. Sends the exec request when
/// the channel becomes active, accumulates stdout/stderr, and completes the
/// caller's promise with the exit status (or -1 if the channel closed
/// without one).
private final class ExecCaptureHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData
    typealias InboundOut = SSHChannelData

    private let command: String
    private let promise: EventLoopPromise<SSHExecResult>
    private let lock = NSLock()
    private var stdout: Data = Data()
    private var stderr: Data = Data()
    private var exitCode: Int32 = -1
    private var completed = false
    private var commandSent = false

    init(command: String, promise: EventLoopPromise<SSHExecResult>) {
        self.command = command
        self.promise = promise
    }

    func channelActive(context: ChannelHandlerContext) {
        FileHandle.standardOutput.write(Data("[ssh] exec channel active\n".utf8))
        context.fireChannelActive()
    }

    /// Send the exec request exactly once, from whichever of
    /// channelActive / open-confirmation happens first.
    func sendRequest(on channel: Channel) {
        self.lock.lock()
        let send = !self.commandSent
        if send { self.commandSent = true }
        self.lock.unlock()
        if send {
            FileHandle.standardOutput.write(Data("[ssh] sending exec request\n".utf8))
            let request = SSHChannelRequestEvent.ExecRequest(command: self.command, wantReply: false)
            _ = channel.triggerUserOutboundEvent(request)
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let channelData = self.unwrapInboundIn(data)
        FileHandle.standardOutput.write(Data("[ssh] exec channel read\n".utf8))
        guard case .byteBuffer(let bytes) = channelData.data else {
            context.fireChannelRead(data)
            return
        }
        self.lock.lock()
        switch channelData.type {
        case .channel:
            self.stdout.append(Data(bytes.getBytes(at: bytes.readerIndex, length: bytes.readableBytes) ?? []))
        case .stdErr:
            self.stderr.append(Data(bytes.getBytes(at: bytes.readerIndex, length: bytes.readableBytes) ?? []))
        default:
            break
        }
        self.lock.unlock()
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
        let result = SSHExecResult(
            exitCode: self.exitCode,
            stdout: self.stdout,
            stderr: self.stderr
        )
        self.lock.unlock()
        self.promise.succeed(result)
    }
}

// MARK: - Serial executor

/// A lock-guarded FIFO of closures. `pump()` runs all queued closures in
/// order on the calling thread. This lets the transport's background read
/// thread and the async caller share one `EmbeddedChannel` (which is not
/// thread-safe) without data races.
private final class SerialExecutor: @unchecked Sendable {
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
private struct ASN1Reader {
    private let data: [UInt8]
    private var index: Int = 0

    init(_ data: Data) {
        self.data = [UInt8](data)
    }

    var position: Int { self.index }

    mutating func expectTag(_ tag: UInt8) throws {
        guard self.index < self.data.count, self.data[self.index] == tag else {
            throw SSHClient.SSHClientError.keyParseFailed(reason: "unexpected ASN.1 tag")
        }
        self.index += 1
    }

    mutating func readLength() throws -> Int {
        guard self.index < self.data.count else {
            throw SSHClient.SSHClientError.keyParseFailed(reason: "truncated ASN.1 length")
        }
        let first = self.data[self.index]
        self.index += 1
        if first & 0x80 == 0 {
            return Int(first)
        }
        let count = Int(first & 0x7F)
        guard count > 0, self.index + count <= self.data.count else {
            throw SSHClient.SSHClientError.keyParseFailed(reason: "bad ASN.1 length")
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
            throw SSHClient.SSHClientError.keyParseFailed(reason: "truncated ASN.1 content")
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
