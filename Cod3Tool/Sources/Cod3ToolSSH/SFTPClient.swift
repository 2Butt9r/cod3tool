//
//  SFTPClient.swift
//  Cod3ToolSSH
//
//  Phase 0, Spike 2: an SFTP v3 (draft-ietf-secsh-filexfer-02) client that
//  runs over an SSH session channel.
//
//  Design notes:
//  - `SSHClient` (Spike 1) only exposes `exec`, so this file defines the
//    `SSHChannelProvider` protocol: anything that can open a session
//    channel with a subsystem request and deliver raw channel data
//    (stdout/stderr/ext) plus exit status, and send raw bytes on that
//    channel. `SSHClient` does not conform yet; a conforming adapter
//    (e.g. one built on NIOSSH child channels) is the follow-up.
//  - SFTP framing: every packet is `uint32 length` (length of
//    type+request-id+body) + `byte type` + `uint32 request-id` + body.
//    SSH_FXP_INIT / SSH_FXP_VERSION carry no request id.
//    All integers big-endian; strings are `uint32 length + UTF8 bytes`.
//  - Responses are correlated to requests by request id. The
//    SSH_FXP_VERSION reply (request id 0) is handled separately during
//    `connect()`.
//  - The provider's data callbacks may fire from a background thread, so
//    all shared state is guarded by a single lock.

import Foundation

// MARK: - Channel provider

/// Kind of raw channel data delivered by an `SSHChannelProvider`.
public enum SSHChannelDataKind: Sendable {
    case stdout
    case stderr
    case ext
}

/// A provider that can open an SSH session channel (with a subsystem
/// request) and move raw bytes in both directions.
public protocol SSHChannelProvider: Sendable {
    /// Open a session channel and install a raw data sink. Returns the
    /// channel id.
    func openChannel(
        subsystem: String,
        onData: @escaping @Sendable (SSHChannelDataKind, Data) -> Void,
        onExit: @escaping @Sendable (Int32) -> Void
    ) async throws -> UInt32

    /// Send raw bytes on an already-open channel.
    func send(_ channel: UInt32, _ data: Data) async throws
}

// MARK: - Remote entry

/// A normalized view of a remote directory entry.
public struct RemoteEntry: Sendable, Equatable {
    public let name: String
    public let isDirectory: Bool
    public let size: UInt64?
    public let mtime: UInt32?
    public let permissions: UInt32?

    public init(name: String, isDirectory: Bool, size: UInt64?, mtime: UInt32?, permissions: UInt32?) {
        self.name = name
        self.isDirectory = isDirectory
        self.size = size
        self.mtime = mtime
        self.permissions = permissions
    }
}

// MARK: - SFTPClient

/// An SFTP v3 client over an `SSHChannelProvider`.
///
/// Typical usage:
/// ```swift
/// let client = SFTPClient(provider: provider)
/// try await client.connect()
/// let entries = try await client.list("/tmp")
/// ```
public final class SFTPClient: @unchecked Sendable {
    /// Errors surfaced by the client.
    public enum SFTPClientError: Error, CustomStringConvertible, Sendable {
        case notConnected
        case alreadyConnected
        case channelClosed
        case protocolError(reason: String)
        case notSupported(operation: String)
        case unexpectedResponse(expected: SFTPType, got: SFTPType)

        public var description: String {
            switch self {
            case .notConnected: return "SFTP client is not connected"
            case .alreadyConnected: return "SFTP client is already connected"
            case .channelClosed: return "SFTP channel closed"
            case .protocolError(let reason): return "SFTP protocol error: \(reason)"
            case .notSupported(let operation): return "SFTP operation not supported: \(operation)"
            case .unexpectedResponse(let expected, let got):
                return "SFTP unexpected response: expected \(expected), got \(got)"
            }
        }
    }

    private let provider: SSHChannelProvider

    private let lock = NSLock()
    private var channel: UInt32?
    private var connected = false
    private var nextRequestId: UInt32 = 1
    /// Pending request responses, keyed by request id.
    private var pending: [UInt32: CheckedContinuation<Data, Error>] = [:]
    /// Accumulated stdout bytes not yet parsed into complete packets.
    private var buffer = Data()
    /// Continuation waiting for the SSH_FXP_VERSION reply in `connect()`.
    private var versionContinuation: CheckedContinuation<UInt32, Error>?
    /// VERSION reply that arrived before `connect()` started waiting.
    private var negotiatedVersion: UInt32?
    /// Responses that arrived before `request()` registered its waiter.
    private var earlyResponses: [UInt32: Result<Data, Error>] = [:]

    public init(provider: SSHChannelProvider) {
        self.provider = provider
    }

    // MARK: Connection

    /// Open the SFTP subsystem channel and complete the SFTP v3 handshake.
    public func connect() async throws {
        lock.lock()
        guard !connected else {
            lock.unlock()
            throw SFTPClientError.alreadyConnected
        }
        lock.unlock()

        let channel = try await provider.openChannel(
            subsystem: "sftp",
            onData: { [weak self] kind, data in self?.handleData(kind: kind, data: data) },
            onExit: { [weak self] _ in self?.handleExit() }
        )
        lock.lock()
        self.channel = channel
        lock.unlock()

        // SSH_FXP_INIT: no request id, body = uint32 protocol version (3).
        var initBody = Data()
        initBody.appendUInt32(3)
        try await sendPacket(type: .init_, requestId: nil, body: initBody)

        // Wait for the SSH_FXP_VERSION reply (it may already have arrived
        // while sendPacket was in flight).
        let version: UInt32
        lock.lock()
        let early = negotiatedVersion
        negotiatedVersion = nil
        lock.unlock()
        if let early {
            version = early
        } else {
            version = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<UInt32, Error>) in
                lock.lock()
                if let arrived = negotiatedVersion {
                    negotiatedVersion = nil
                    lock.unlock()
                    cont.resume(returning: arrived)
                } else {
                    versionContinuation = cont
                    lock.unlock()
                }
            }
        }
        guard version == 3 else {
            throw SFTPClientError.protocolError(reason: "server negotiated SFTP version \(version), expected 3")
        }
        lock.lock()
        connected = true
        lock.unlock()
    }

    /// Close the channel and drop all pending requests.
    public func disconnect() {
        let (ch, pending): (UInt32?, [UInt32: CheckedContinuation<Data, Error>]) = {
            lock.lock()
            defer { lock.unlock() }
            connected = false
            let c = self.channel
            self.channel = nil
            let p = self.pending
            self.pending = [:]
            return (c, p)
        }()
        for (_, cont) in pending {
            cont.resume(throwing: SFTPClientError.channelClosed)
        }
        _ = ch
    }

    // MARK: Operations

    /// Resolve `path` to its canonical form.
    public func realpath(_ path: String) async throws -> String {
        let body = Data().appendingString(path)
        var response = try await request(.realpath, body: body)
        // SSH_FXP_NAME: uint32 count + (string filename, string realpath)*
        let count = response.readUInt32()
        guard count >= 1 else {
            throw SFTPClientError.protocolError(reason: "REALPATH returned no entries")
        }
        _ = response.readString() // filename (may be empty)
        guard let resolved = response.readString() else {
            throw SFTPClientError.protocolError(reason: "REALPATH response truncated")
        }
        return resolved
    }

    /// List a directory: OPENDIR + READDIR loop until EOF + CLOSE.
    /// The path is canonicalized first.
    public func list(_ path: String) async throws -> [RemoteEntry] {
        let real = try await realpath(path)
        let handle = try await openDirectory(real)

        var entries: [RemoteEntry] = []
        do {
        while true {
            var response = try await request(.readdir, body: Data().appendingString(handle))
            // SSH_FXP_NAME: uint32 count + (string filename, string longentry, attrs)*
            let count = response.readUInt32()
            if count == 0 { break } // EOF
            for _ in 0..<count {
                guard let filename = response.readString(),
                      let _longentry = response.readString()
                else {
                    throw SFTPClientError.protocolError(reason: "READDIR response truncated")
                }
                let attrs = Self.parseAttributes(response)
                response.removeFirst(Swift.min(Self.attributesByteCount(response), response.count))
                if filename == "." || filename == ".." { continue }
                let permissions = attrs.permissions
                entries.append(RemoteEntry(
                    name: filename,
                    isDirectory: (permissions ?? 0) & 0o040_000 != 0,
                    size: attrs.size,
                    mtime: attrs.mtime,
                    permissions: permissions
                ))
            }
        }
        } catch {
            try? await closeHandle(handle)
            throw error
        }
        try? await closeHandle(handle)
        return entries
    }

    /// Stat a file or directory (path is canonicalized first).
    public func stat(_ path: String) async throws -> SFTPAttributes {
        let real = try await realpath(path)
        let response = try await request(.stat, body: Data().appendingString(real))
        return Self.parseAttributes(response)
    }

    /// Read up to `length` bytes starting at `offset`.
    /// The path is canonicalized first.
    public func read(_ path: String, offset: UInt64, length: Int) async throws -> Data {
        let real = try await realpath(path)
        let handle = try await openFile(real, flags: [.read])

        var result = Data()
        var position = offset
        var remaining = UInt64(max(0, length))
        while remaining > 0 {
            let want = Swift.min(UInt64(32 * 1024), remaining)
            var body = Data()
            body.appendString(handle)
            body.appendUInt64(position)
            body.appendUInt32(UInt32(want))
            var response = try await request(.read, body: body)
            // SSH_FXP_DATA: uint32 length + data
            let chunkLength = response.readUInt32()
            if chunkLength == 0 { break } // EOF
            let chunk = response.readBytes(Int(chunkLength)) ?? Data()
            guard !chunk.isEmpty else { break }
            result.append(chunk)
            position += UInt64(chunk.count)
            remaining -= UInt64(chunk.count)
        }
        try? await closeHandle(handle)
        return result
    }

    /// Write `data` to `path`, creating the file if needed.
    /// With `truncate == true` the file is truncated to zero length first.
    /// The path is canonicalized first.
    public func write(_ path: String, data: Data, truncate: Bool) async throws {
        let real = try await realpath(path)
        var flags: SFTPOpenFlags = [.write, .create]
        if truncate { flags.insert(.truncate) }
        let handle = try await openFile(real, flags: flags)

        var position: UInt64 = 0
        let chunks = data.chunked(32 * 1024)
        for chunk in chunks {
            var body = Data()
            body.appendString(handle)
            body.appendUInt64(position)
            body.appendUInt32(UInt32(chunk.count))
            body.append(chunk)
            _ = try await request(.write, body: body)
            position += UInt64(chunk.count)
        }
        try? await closeHandle(handle)
    }

    /// Create a directory with permissions 0o755.
    public func mkdir(_ path: String) async throws {
        var attrs = SFTPAttributes()
        attrs.flags = [.permissions, .acmodtime]
        attrs.permissions = 0o755
        attrs.atime = 0
        attrs.mtime = 0
        let body = Data().appendingString(path).appending(Self.encodeAttributes(attrs))
        _ = try await request(.mkdir, body: body)
    }

    /// Rename (move) a file or directory.
    public func rename(_ old: String, _ new: String) async throws {
        var body = Data()
        body.appendString(old)
        body.appendString(new)
        _ = try await request(.rename, body: body)
    }

    /// Remove a file or empty directory.
    public func remove(_ path: String) async throws {
        _ = try await request(.remove, body: Data().appendingString(path))
    }

    /// Remove a file or empty directory (`SFTPClientProtocol` spelling).
    public func delete(_ path: String) async throws {
        try await remove(path)
    }

    // MARK: Request/response core

    /// Build a packet, send it on the channel, and await the matching
    /// response body. If the response is SSH_FXP_STATUS with a non-success
    /// code, an `SFTPStatusError` is thrown.
    func request(_ type: SFTPType, body: Data) async throws -> Data {
        lock.lock()
        guard let channel, connected else {
            lock.unlock()
            throw SFTPClientError.notConnected
        }
        _ = channel
        let id = nextRequestId
        nextRequestId = id &+ 1
        if nextRequestId == 0 { nextRequestId = 1 } // never reuse id 0
        lock.unlock()

        try await sendPacket(type: type, requestId: id, body: body)

        // The response may already have arrived while sending.
        lock.lock()
        let early = earlyResponses.removeValue(forKey: id)
        lock.unlock()
        if let early { return try early.get() }
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
            lock.lock()
            if let arrived = earlyResponses.removeValue(forKey: id) {
                lock.unlock()
                cont.resume(with: arrived)
            } else {
                pending[id] = cont
                lock.unlock()
            }
        }
    }

    /// Frame a packet (`uint32 length + byte type + uint32 id + body`)
    /// and send it on the channel. A nil request id (SSH_FXP_INIT) omits
    /// the id field entirely.
    private func sendPacket(type: SFTPType, requestId: UInt32?, body: Data) async throws {
        var packet = Data()
        packet.appendUInt32(UInt32(1 + (requestId == nil ? 0 : 4) + body.count))
        packet.append(type.rawValue)
        if let requestId { packet.appendUInt32(requestId) }
        packet.append(body)
        let channel = {
            lock.lock()
            defer { lock.unlock() }
            return self.channel
        }()
        guard let channel else { throw SFTPClientError.notConnected }
        try await provider.send(channel, packet)
    }

    // MARK: Channel callbacks

    private func handleData(kind: SSHChannelDataKind, data: Data) {
        guard kind == .stdout else { return }
        lock.lock()
        buffer.append(data)
        lock.unlock()

        // Parse as many complete packets as the buffer holds.
        var frames: [(type: UInt32, requestId: UInt32, body: Data)] = []
        while true {
            lock.lock()
            guard buffer.count >= 4 else { lock.unlock(); break }
            let length = buffer.readUInt32(at: 0) ?? 0
            guard UInt64(length) >= 5, UInt64(length) <= UInt64(buffer.count - 4) else {
                lock.unlock(); break
            }
            let frame = Data(buffer.subdata(in: (buffer.startIndex + 4)..<(buffer.startIndex + 4 + Int(length))))
            buffer.removeSubrange(0..<4 + Int(length))
            lock.unlock()

            guard frame.count >= 5,
                  let requestId = frame.readUInt32(at: 1)
            else {
                continue
            }
            let type = UInt32(frame[frame.startIndex])
            frames.append((type, requestId, Data(frame.subdata(in: 5..<frame.count))))
        }

        for frame in frames {
            if frame.type == UInt32(SFTPType.version.rawValue) {
                // SSH_FXP_VERSION reply has no request id: the uint32 right
                // after the type byte (parsed above as requestId) is the
                // negotiated protocol version.
                let version: UInt32? = frame.requestId
                lock.lock()
                let cont = versionContinuation
                versionContinuation = nil
                if cont == nil { negotiatedVersion = version ?? 0 }
                lock.unlock()
                cont?.resume(returning: version ?? 0)
            } else {
                let result: Result<Data, Error>
                if frame.type == UInt32(SFTPType.status.rawValue) {
                    let code = frame.body.readUInt32(at: 0) ?? 0
                    let message = frame.body.readString(at: 4) ?? ""
                    if code == SFTPStatus.success.rawValue {
                        result = .success(Data())
                    } else if let status = SFTPStatus(rawValue: code) {
                        result = .failure(SFTPStatusError(code: status, message: message))
                    } else {
                        result = .failure(SFTPStatusError(code: .failure, message: "unknown status code \(code): \(message)"))
                    }
                } else {
                    result = .success(frame.body)
                }
                lock.lock()
                let cont = pending.removeValue(forKey: frame.requestId)
                if cont == nil {
                    // Waiter not registered yet (response beat request()).
                    earlyResponses[frame.requestId] = result
                }
                lock.unlock()
                cont?.resume(with: result)
            }
        }
    }

    private func handleExit() {
        lock.lock()
        let pending = self.pending
        self.pending = [:]
        let versionCont = versionContinuation
        versionContinuation = nil
        connected = false
        channel = nil
        lock.unlock()
        for (_, cont) in pending {
            cont.resume(throwing: SFTPClientError.channelClosed)
        }
        versionCont?.resume(throwing: SFTPClientError.channelClosed)
    }

    // MARK: Handle helpers

    private func openFile(_ path: String, flags: SFTPOpenFlags) async throws -> String {
        var body = Data()
        body.appendString(path)
        body.appendUInt32(flags.rawValue)
        body.appendUInt32(0) // empty attrs
        var response = try await request(.open, body: body)
        // SSH_FXP_HANDLE: string handle
        guard let handle = response.readString() else {
            throw SFTPClientError.protocolError(reason: "OPEN response truncated")
        }
        return handle
    }

    private func openDirectory(_ path: String) async throws -> String {
        var response = try await request(.opendir, body: Data().appendingString(path))
        guard let handle = response.readString() else {
            throw SFTPClientError.protocolError(reason: "OPENDIR response truncated")
        }
        return handle
    }

    private func closeHandle(_ handle: String) async throws {
        _ = try await request(.close, body: Data().appendingString(handle))
    }

    // MARK: Attributes

    /// Parse an SSH_FXP_ATTRS body (flags + fields) into `SFTPAttributes`.
    internal static func parseAttributes(_ body: Data) -> SFTPAttributes {
        var attrs = SFTPAttributes()
        let flagsRaw = body.readUInt32(at: 0)
        attrs.flags = SFTPAttrFlags(rawValue: flagsRaw ?? 0)
        var offset = 4
        func take(_ count: Int) -> Data? {
            guard offset + count <= body.count else { return nil }
            defer { offset += count }
            return Data(body.subdata(in: (body.startIndex + offset)..<(body.startIndex + offset + count)))
        }
        func takeUInt32() -> UInt32? { take(4)?.readUInt32(at: 0) }
        func takeUInt64() -> UInt64? {
            guard let b = take(8) else { return nil }
            return b.readUInt64(at: 0)
        }
        func takeString() -> String? {
            guard let len = takeUInt32() else { return nil }
            guard let b = take(Int(len)) else { return nil }
            return String(decoding: b, as: UTF8.self)
        }

        if attrs.flags.contains(.size) { attrs.size = takeUInt64() }
        if attrs.flags.contains(.uidgid) {
            attrs.uid = takeUInt32()
            attrs.gid = takeUInt32()
        }
        if attrs.flags.contains(.permissions) { attrs.permissions = takeUInt32() }
        if attrs.flags.contains(.acmodtime) {
            attrs.atime = takeUInt32()
            attrs.mtime = takeUInt32()
        }
        if attrs.flags.contains(.extended) {
            let count = takeUInt32() ?? 0
            for _ in 0..<count {
                _ = takeString() // tag
                _ = takeString() // data
            }
        }
        return attrs
    }

    /// Encode `SFTPAttributes` as an SSH_FXP_ATTRS body (flags + fields).
    internal static func encodeAttributes(_ attrs: SFTPAttributes) -> Data {
        var body = Data()
        body.appendUInt32(attrs.flags.rawValue)
        if attrs.flags.contains(.size) { body.appendUInt64(attrs.size ?? 0) }
        if attrs.flags.contains(.uidgid) {
            body.appendUInt32(attrs.uid ?? 0)
            body.appendUInt32(attrs.gid ?? 0)
        }
        if attrs.flags.contains(.permissions) { body.appendUInt32(attrs.permissions ?? 0) }
        if attrs.flags.contains(.acmodtime) {
            body.appendUInt32(attrs.atime ?? 0)
            body.appendUInt32(attrs.mtime ?? 0)
        }
        if attrs.flags.contains(.extended) {
            body.appendUInt32(0) // no extended pairs
        }
        return body
    }

    /// Byte length of the SSH_FXP_ATTRS structure at the start of `body`
    /// (used to advance past one entry's attrs inside SSH_FXP_NAME).
    internal static func attributesByteCount(_ body: Data) -> Int {
        let flags = SFTPAttrFlags(rawValue: body.readUInt32(at: 0) ?? 0)
        var count = 4
        if flags.contains(.size) { count += 8 }
        if flags.contains(.uidgid) { count += 8 }
        if flags.contains(.permissions) { count += 4 }
        if flags.contains(.acmodtime) { count += 8 }
        if flags.contains(.extended) {
            var offset = count
            let pairs = body.readUInt32(at: offset) ?? 0
            offset += 4
            for _ in 0..<pairs {
                for _ in 0..<2 {
                    let len = body.readUInt32(at: offset) ?? 0
                    offset += 4 + Int(len)
                }
            }
            count = offset
        }
        return count
    }
}

// MARK: - Big-endian encoding helpers

extension Data {
    /// Append a big-endian uint32.
    mutating func appendUInt32(_ value: UInt32) {
        append(UInt8((value >> 24) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8(value & 0xFF))
    }

    /// Append a big-endian uint64.
    mutating func appendUInt64(_ value: UInt64) {
        appendUInt32(UInt32((value >> 32) & 0xFFFF_FFFF))
        appendUInt32(UInt32(value & 0xFFFF_FFFF))
    }

    /// Return a copy with a length-prefixed UTF-8 string appended.
    func appendingString(_ value: String) -> Data {
        var copy = self
        copy.appendString(value)
        return copy
    }

    /// Return a copy with `other` appended.
    func appending(_ other: Data) -> Data {
        var copy = self
        copy.append(other)
        return copy
    }

    /// Append a length-prefixed UTF-8 string.
    mutating func appendString(_ value: String) {
        let bytes = Data(value.utf8)
        appendUInt32(UInt32(bytes.count))
        append(bytes)
    }

    /// Read a big-endian uint32 at a byte offset (nil if out of range).
    func readUInt32(at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= count else { return nil }
        let b = [UInt8](self)
        return (UInt32(b[offset]) << 24) | (UInt32(b[offset + 1]) << 16)
            | (UInt32(b[offset + 2]) << 8) | UInt32(b[offset + 3])
    }

    /// Read a big-endian uint64 at a byte offset (nil if out of range).
    func readUInt64(at offset: Int) -> UInt64? {
        guard let hi = readUInt32(at: offset), let lo = readUInt32(at: offset + 4) else { return nil }
        return (UInt64(hi) << 32) | UInt64(lo)
    }

    /// Read a length-prefixed UTF-8 string at a byte offset (nil if
    /// truncated or invalid UTF-8).
    func readString(at offset: Int) -> String? {
        guard let length = readUInt32(at: offset),
              offset + 4 + Int(length) <= count
        else { return nil }
        let bytes = [UInt8](self)[(offset + 4)..<(offset + 4 + Int(length))]
        guard let s = String(data: Data(bytes), encoding: .utf8) else { return nil }
        return s
    }

    /// Read exactly `count` bytes at a byte offset (nil if out of range).
    func readBytes(_ count: Int, at offset: Int = 0) -> Data? {
        guard count >= 0, offset + count <= self.count else { return nil }
        return Data([UInt8](self)[offset..<(offset + count)])
    }

    /// Read a length-prefixed UTF-8 string, consuming it (offset 0).
    mutating func readString() -> String? {
        guard let length = readUInt32(at: 0), 4 + Int(length) <= count else { return nil }
        let bytes = [UInt8](self)[4..<(4 + Int(length))]
        removeSubrange(startIndex..<(startIndex + 4 + Int(length)))
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Read a big-endian uint32, consuming it (offset 0).
    mutating func readUInt32() -> UInt32 {
        let value = readUInt32(at: 0) ?? 0
        removeSubrange(startIndex..<(startIndex + Swift.min(4, count)))
        return value
    }
}

// MARK: - Protocol conformance

/// `SFTPClient` is the iOS implementation of the platform-agnostic
/// `SFTPClientProtocol` (rules.md §3.4).
extension SFTPClient: SFTPClientProtocol {}

extension Data {
    /// Split into non-overlapping chunks of at most `size` bytes.
    func chunked(_ size: Int) -> [Data] {
        guard size > 0, !isEmpty else { return [] }
        var result: [Data] = []
        var start = 0
        while start < count {
            let end = Swift.min(start + size, count)
            result.append(subdata(in: start..<end))
            start = end
        }
        return result
    }
}
