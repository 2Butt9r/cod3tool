//
//  Transport.swift
//  Cod3ToolCore
//
//  Transport abstraction for the SSH client (Cod3ToolSSH, NIOSSH).
//
//  The SSH session needs a bidirectional byte stream. Two backends are planned:
//    - TCPTransport: local TCP connection (used for local testing and the
//      direct-connect flow).
//    - A WebSocket relay transport (Phase 1, not implemented yet): the
//      `Transport` protocol is the stable seam for it.
//
//  Pure Foundation + Swift Concurrency only (rules.md §3.4).
//

import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// MARK: - Transport protocol

/// A bidirectional byte stream that the SSH client can attach to.
public protocol Transport: Sendable {
    /// Called with each chunk of bytes received from the peer.
    /// Set before calling `connect()`; may be read/written from any context.
    var onChunk: ((Data) -> Void)? { get set }

    /// Establish the connection. Throws on failure.
    func connect() async throws

    /// Send bytes to the peer.
    func send(_ data: Data) async throws

    /// Close the connection and release resources.
    func close() async
}

// MARK: - Endpoint

/// A TCP endpoint (host + port).
public struct TCPEndpoint: Sendable, Hashable {
    public let host: String
    public let port: UInt16

    public init(host: String, port: UInt16) {
        self.host = host
        self.port = port
    }
}

// MARK: - TCP transport

/// A `Transport` backed by a plain BSD TCP socket.
///
/// Implementation notes:
/// - `connect()` performs a blocking `connect()` inside a detached task, then
///   starts a read loop that feeds 64 KB chunks into `onChunk`.
/// - `send()` performs a blocking send inside a detached task.
/// - Linux (Glibc) is the fully supported path (CI runs Linux).
///   Windows is a placeholder (fatalError) because CI only runs Linux.
public final class TCPTransport: Transport, @unchecked Sendable {
    public let endpoint: TCPEndpoint

    public var onChunk: ((Data) -> Void)?

    private var fd: Int32 = -1
    private var readTask: Task<Void, Never>?
    private let lock = NSLock()

    public init(endpoint: TCPEndpoint) {
        self.endpoint = endpoint
    }

    public func connect() async throws {
        let fd = try await Task.detached(priority: .userInitiated) {
            try Self.blockingConnect(
                host: self.endpoint.host,
                port: self.endpoint.port
            )
        }.value

        lock.lock()
        self.fd = fd
        lock.unlock()

        // Start the read loop.
        readTask = Task.detached(priority: .userInitiated) { [weak self] in
            self?.runReadLoop()
        }
    }

    public func send(_ data: Data) async throws {
        lock.lock()
        let f = self.fd
        lock.unlock()
        guard f >= 0 else { throw TransportError.notConnected }
        try await Task.detached(priority: .userInitiated) {
            try Self.blockingSend(fd: f, data: data)
        }.value
    }

    public func close() async {
        lock.lock()
        let fd = self.fd
        self.fd = -1
        lock.unlock()
        readTask?.cancel()
        readTask = nil
        if fd >= 0 {
            #if os(Windows)
            // No-op: TCPTransport is not implemented on Windows yet.
            #elseif canImport(Glibc)
            _ = SwiftGlibc.close(fd)
            #else
            _ = Darwin.close(fd)
            #endif
        }
    }

    // MARK: Read loop

    private func runReadLoop() {
        let bufferSize = 64 * 1024
        while !Task.isCancelled {
            let f = lock.lock()
            let fd = self.fd
            lock.unlock()
            guard fd >= 0 else { break }

            #if os(Windows)
            fatalError("TCPTransport is not implemented on Windows yet")
            #else
            var buffer = [UInt8](repeating: 0, count: bufferSize)
            #if canImport(Glibc)
            // recv returns __ssize_t (UInt64) on swift-corelibs-foundation;
            // compare as Int64 to avoid a signed/unsigned mix error.
            let n = Int64(SwiftGlibc.recv(fd, &buffer, bufferSize, 0))
            #else
            let n = Darwin.recv(fd, &buffer, bufferSize, 0)
            #endif
            if n <= 0 { break } // peer closed or error
            let chunk = Data(buffer[0..<Int(n)])
            onChunk?(chunk)
            #endif
        }
        // Signal EOF / error to the rest of the stack by closing.
        Task { await close() }
    }

    // MARK: Blocking socket helpers

    private static func blockingConnect(host: String, port: UInt16) throws -> Int32 {
        #if os(Windows)
        fatalError("TCPTransport is not implemented on Windows yet")
        #else
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian

        var resolved = false
        // inet_addr returns in_addr_t (UInt32), not Optional; INADDR_NONE marks failure.
        let ip = inet_addr(host)
        if ip != 0xFFFFFFFF {
            addr.sin_addr.s_addr = ip
            resolved = true
        }
        if !resolved {
            let hints = UnsafeMutablePointer<addrinfo>.allocate(capacity: 1)
            hints.initialize(to: addrinfo())
            let out = UnsafeMutablePointer<UnsafeMutablePointer<addrinfo>?>.allocate(capacity: 1)
            out.initialize(to: nil)
            defer {
                out.deinitialize(count: 1)
                out.deallocate()
                hints.deinitialize(count: 1)
                hints.deallocate()
            }
            hints.pointee.ai_family = AF_INET
            // SOCK_STREAM is an opaque __socket_type on Linux Glibc; value is 1.
            hints.pointee.ai_socktype = 1
            let status = getaddrinfo(host, String(port), hints, out)
            guard status == 0, let info = out.pointee else {
                throw TransportError.dnsFailure
            }
            defer { freeaddrinfo(info) }
            let len = Int(info.pointee.ai_addrlen)
            guard let src = info.pointee.ai_addr else {
                throw TransportError.dnsFailure
            }
            memcpy(&addr, src, len)
        }

        let fd32: Int32
        #if canImport(Glibc)
        // On Linux socket() returns __socket_type (UInt32); convert to Int32 fd.
        // SOCK_STREAM is an opaque __socket_type on Linux Glibc; value is 1.
        fd32 = Int32(SwiftGlibc.socket(AF_INET, 1, 0))
        #else
        fd32 = socket(AF_INET, SOCK_STREAM, 0)
        #endif
        guard fd32 >= 0 else { throw TransportError.socketSetupFailed }

        let status = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                #if canImport(Glibc)
                // On Linux the bare name resolves to a SwiftGlibc instance method;
                // qualify the global C function explicitly.
                SwiftGlibc.connect(fd32, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                #else
                Darwin.connect(fd32, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                #endif
            }
        }
        if status != 0 {
            #if canImport(Glibc)
            _ = SwiftGlibc.close(fd32)
            #else
            _ = Darwin.close(fd32)
            #endif
            throw TransportError.connectionRefused
        }
        return fd32
        #endif
    }

    private static func blockingSend(fd: Int32, data: Data) throws {
        #if os(Windows)
        fatalError("TCPTransport is not implemented on Windows yet")
        #else
        let sent = data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Int in
            guard let base = raw.baseAddress else { return 0 }
            #if canImport(Glibc)
            return SwiftGlibc.send(fd, base, raw.count, 0)
            #else
            return Darwin.send(fd, base, raw.count, 0)
            #endif
        }
        if sent < 0 {
            throw TransportError.sendFailed
        }
        #endif
    }
}

// MARK: - Errors

public enum TransportError: Error, Sendable {
    case notConnected
    case socketSetupFailed
    case dnsFailure
    case connectionRefused
    case sendFailed
}
