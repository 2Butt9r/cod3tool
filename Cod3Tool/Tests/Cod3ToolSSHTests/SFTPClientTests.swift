//
//  SFTPClientTests.swift
//  Cod3ToolSSHTests
//
//  Pure-logic tests for the SFTP v3 client: wire framing, attribute
//  encode/parse round-trips, request/response handling against an
//  in-memory mock `SSHChannelProvider`, and big-endian string encoding.
//  No network, no real SSH server.
//

import XCTest
import Foundation
@testable import Cod3ToolSSH

// MARK: - In-memory mock provider

/// Records every byte the client sends and lets tests feed response
/// packets back into the client through the captured `onData` sink.
final class MockChannelProvider: SSHChannelProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var _onData: ((SSHChannelDataKind, Data) -> Void)?
    private(set) var sent: [Data] = []
    var channelID: UInt32 = 7

    func openChannel(
        subsystem: String,
        onData: @escaping @Sendable (SSHChannelDataKind, Data) -> Void,
        onExit: @escaping @Sendable (Int32) -> Void
    ) async throws -> UInt32 {
        lock.lock()
        _onData = { kind, data in onData(kind, data) }
        let id = channelID
        lock.unlock()
        return id
    }

    func send(_ channel: UInt32, _ data: Data) async throws {
        lock.lock()
        sent.append(data)
        lock.unlock()
        // Auto-reply SSH_FXP_VERSION (no request id; the uint32 after the
        // type byte is the negotiated version) to SSH_FXP_INIT.
        if data.count >= 5, data[data.startIndex + 4] == SFTPType.init_.rawValue {
            feed(type: .version, requestId: 3, body: Data())
        }
    }

    var sentJoined: Data {
        lock.lock()
        defer { lock.unlock() }
        return sent.reduce(into: Data()) { $0.append($1) }
    }

    /// Feed a complete SFTP response packet (type + request id + body)
    /// to the client as if it arrived on the channel stdout.
    func feed(type: SFTPType, requestId: UInt32, body: Data) {
        var packet = Data()
        packet.appendUInt32(UInt32(5 + body.count))
        packet.append(type.rawValue)
        packet.appendUInt32(requestId)
        packet.append(body)
        lock.lock()
        let sink = _onData
        lock.unlock()
        sink?(.stdout, packet)
    }

    /// Convenience: SSH_FXP_STATUS response.
    func feedStatus(requestId: UInt32, code: SFTPStatus, message: String) {
        var body = Data()
        body.appendUInt32(code.rawValue)
        body.appendString(message)
        feed(type: .status, requestId: requestId, body: body)
    }
}

// MARK: - Helpers

private func nameBody(entries: [(String, String, Data)]) -> Data {
    // SSH_FXP_NAME: uint32 count + (string filename, string longentry, attrs)*
    var body = Data()
    body.appendUInt32(UInt32(entries.count))
    for (filename, longentry, attrs) in entries {
        body.appendString(filename)
        body.appendString(longentry)
        body.append(attrs)
    }
    return body
}

private func attrsBody(
    flags: SFTPAttrFlags,
    size: UInt64? = nil,
    permissions: UInt32? = nil,
    atime: UInt32? = nil,
    mtime: UInt32? = nil
) -> Data {
    var a = SFTPAttributes()
    a.flags = flags
    a.size = size
    a.permissions = permissions
    a.atime = atime
    a.mtime = mtime
    return SFTPClient.encodeAttributes(a)
}

// MARK: - Tests

final class SFTPClientTests: XCTestCase {

    // MARK: 1. Framing

    func testConnectSendsCorrectInitFraming() async throws {
        let provider = MockChannelProvider()
        let client = SFTPClient(provider: provider)
        try await client.connect()

        // First packet must be SSH_FXP_INIT (type 1, no request id),
        // body = uint32 version 3.
        let first = provider.sent[0]
        XCTAssertEqual(first.count, 4 + 1 + 4) // length + type + body
        XCTAssertEqual(first.readUInt32(at: 0), 5, "length = 1 + body(4), excludes itself")
        XCTAssertEqual(first[first.startIndex + 4], SFTPType.init_.rawValue)
        XCTAssertEqual(first.readUInt32(at: 5), 3, "body is protocol version 3")
    }

    func testRequestFramingAndRequestIdIncrement() async throws {
        let provider = MockChannelProvider()
        let client = SFTPClient(provider: provider)
        try await client.connect()

        // REALPATH request: id should be 1 (INIT used 0).
        let task = Task { try await client.realpath("/tmp") }
        // Wait until the client has sent the REALPATH packet.
        while provider.sent.count < 2 {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        let req = provider.sent[1]
        // body = string "/tmp" (4 + 4 bytes)
        XCTAssertEqual(req.readUInt32(at: 0), 5 + 8, "length field")
        XCTAssertEqual(req[req.startIndex + 4], SFTPType.realpath.rawValue)
        XCTAssertEqual(req.readUInt32(at: 5), 1, "first request id after INIT is 1")
        XCTAssertEqual(req.readString(at: 9), "/tmp", "body is the path string")

        // Respond: SSH_FXP_NAME with one entry -> realpath resolves.
        provider.feed(
            type: .name,
            requestId: 1,
            body: nameBody(entries: [("", "/tmp", Data())])
        )
        let resolved = try await task.value
        XCTAssertEqual(resolved, "/tmp")
    }

    // MARK: 2. parseAttributes / encodeAttributes round-trips

    func testAttributesRoundTripSizePermissionsMtime() {
        var original = SFTPAttributes()
        original.flags = [.size, .permissions, .acmodtime]
        original.size = 0xDEAD_BEEF
        original.permissions = 0o100_644
        original.atime = 1_000_000
        original.mtime = 2_000_000

        let encoded = SFTPClient.encodeAttributes(original)
        let parsed = SFTPClient.parseAttributes(encoded)

        XCTAssertEqual(parsed, original)
        XCTAssertEqual(parsed.size, 0xDEAD_BEEF)
        XCTAssertEqual(parsed.permissions, 0o100_644)
        XCTAssertEqual(parsed.atime, 1_000_000)
        XCTAssertEqual(parsed.mtime, 2_000_000)
    }

    func testAttributesRoundTripSizeOnly() {
        var original = SFTPAttributes()
        original.flags = [.size]
        original.size = 12345

        let parsed = SFTPClient.parseAttributes(SFTPClient.encodeAttributes(original))
        XCTAssertEqual(parsed, original)
        XCTAssertEqual(parsed.size, 12345)
        XCTAssertNil(parsed.permissions)
        XCTAssertNil(parsed.mtime)
    }

    func testParseAttributesMissingFieldsAreNil() {
        // Flag says size+permissions but the bytes only carry the size.
        var body = Data()
        body.appendUInt32(SFTPAttrFlags([.size, .permissions]).rawValue)
        body.appendUInt64(42)
        let parsed = SFTPClient.parseAttributes(body)
        XCTAssertEqual(parsed.size, 42)
        XCTAssertNil(parsed.permissions, "truncated field must be nil")
        XCTAssertNil(parsed.mtime)
    }

    func testParseAttributesEmptyFlags() {
        var body = Data()
        body.appendUInt32(0)
        let parsed = SFTPClient.parseAttributes(body)
        XCTAssertEqual(parsed.flags, [])
        XCTAssertNil(parsed.size)
        XCTAssertNil(parsed.permissions)
        XCTAssertNil(parsed.atime)
        XCTAssertNil(parsed.mtime)
    }

    // MARK: 3. Mock response flow

    func testListWithMockResponses() async throws {
        let provider = MockChannelProvider()
        let client = SFTPClient(provider: provider)
        try await client.connect()

        let listTask = Task { try await client.list("/data") }

        // Wait for the REALPATH request (id 1).
        while provider.sent.count < 2 {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        provider.feed(
            type: .name,
            requestId: 1,
            body: nameBody(entries: [("", "/data", Data())])
        )

        // Wait for OPENDIR (id 2).
        while provider.sent.count < 3 {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTAssertEqual(provider.sent[2][provider.sent[2].startIndex + 4], SFTPType.opendir.rawValue)
        XCTAssertEqual(provider.sent[2].readUInt32(at: 5), 2)
        var handleBody = Data()
        handleBody.appendString("dir-handle-1")
        provider.feed(type: .handle, requestId: 2, body: handleBody)

        // Wait for READDIR (id 3): reply with two entries, "." filtered out.
        while provider.sent.count < 4 {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTAssertEqual(provider.sent[3][provider.sent[3].startIndex + 4], SFTPType.readdir.rawValue)
        let fileAttrs = attrsBody(
            flags: [.size, .permissions, .acmodtime],
            size: 100,
            permissions: 0o100_644,
            mtime: 1_234
        )
        let dirAttrs = attrsBody(
            flags: [.permissions],
            permissions: 0o40755
        )
        provider.feed(
            type: .name,
            requestId: 3,
            body: nameBody(entries: [
                (".", "drwxr-xr-x 1 0 0 4096 Jan 1 00:00 .", dirAttrs),
                ("a.txt", "-rw-r--r-- 1 0 0 100 Jan 1 00:00 a.txt", fileAttrs)
            ])
        )

        // Wait for the next READDIR (id 4): EOF (count 0).
        while provider.sent.count < 5 {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        provider.feed(type: .name, requestId: 4, body: nameBody(entries: []))

        // Wait for CLOSE (id 5).
        while provider.sent.count < 6 {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTAssertEqual(provider.sent[5][provider.sent[5].startIndex + 4], SFTPType.close.rawValue)
        provider.feedStatus(requestId: 5, code: .success, message: "")

        let entries = try await listTask.value
        XCTAssertEqual(entries.count, 1, "'.' entry must be filtered out")
        XCTAssertEqual(entries[0].name, "a.txt")
        XCTAssertFalse(entries[0].isDirectory)
        XCTAssertEqual(entries[0].size, 100)
        XCTAssertEqual(entries[0].mtime, 1_234)
        XCTAssertEqual(entries[0].permissions, 0o100_644)
    }

    func testNonSuccessStatusThrowsSFTPStatusError() async throws {
        let provider = MockChannelProvider()
        let client = SFTPClient(provider: provider)
        try await client.connect()

        let task = Task { try await client.realpath("/nope") }
        while provider.sent.count < 2 {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        provider.feedStatus(requestId: 1, code: .permissionDenied, message: "denied by server")

        do {
            _ = try await task.value
            XCTFail("expected SFTPStatusError")
        } catch let error as SFTPStatusError {
            XCTAssertEqual(error.code, .permissionDenied)
            XCTAssertEqual(error.message, "denied by server")
        }
    }

    // MARK: 4. Big-endian string encoding

    func testBigEndianStringEncodingWithChineseFilename() {
        let name = "測試.txt"
        var data = Data()
        data.appendString(name)

        let utf8 = Data(name.utf8)
        XCTAssertEqual(utf8.count, 10, "測(3)+試(3)+.(1)+t(1)+x(1)+t(1)")
        XCTAssertEqual(data.count, 4 + utf8.count)
        XCTAssertEqual(data.readUInt32(at: 0), 10, "length prefix is byte count, big-endian")
        XCTAssertEqual(data.readBytes(Int(data.count - utf8.count), at: 4), utf8)
        XCTAssertEqual(data.readString(at: 0), name, "round-trips through readString")
    }

    func testBigEndianIntegerEncoding() {
        var data = Data()
        data.appendUInt32(0x0102_0304)
        data.appendUInt64(0x0102_0304_0506_0708)
        XCTAssertEqual([UInt8](data), [0x01, 0x02, 0x03, 0x04, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08])
        XCTAssertEqual(data.readUInt32(at: 0), 0x0102_0304)
        XCTAssertEqual(data.readUInt64(at: 4), 0x0102_0304_0506_0708)
    }

    // MARK: 5. SFTPClientProtocol operations (stat / read / write / mkdir / rename / delete)

    /// Wait until the client has sent at least `count` packets, then return
    /// the packet at index `index`.
    private func waitForPacket(_ provider: MockChannelProvider, count: Int, index: Int) async throws -> Data {
        while provider.sent.count < count {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        return provider.sent[index]
    }

    /// REALPATH reply resolving `path` to itself.
    private func feedRealpath(_ provider: MockChannelProvider, requestId: UInt32, path: String) {
        provider.feed(
            type: .name,
            requestId: requestId,
            body: nameBody(entries: [("", path, Data())])
        )
    }

    func testStatProtocolOperation() async throws {
        let provider = MockChannelProvider()
        let client = SFTPClient(provider: provider)
        try await client.connect()
        let api: SFTPClientProtocol = client

        let task = Task { try await api.stat("/data/a.txt") }
        _ = try await waitForPacket(provider, count: 2, index: 1)
        XCTAssertEqual(provider.sent[1][provider.sent[1].startIndex + 4], SFTPType.realpath.rawValue)
        feedRealpath(provider, requestId: 1, path: "/data/a.txt")

        _ = try await waitForPacket(provider, count: 3, index: 2)
        XCTAssertEqual(provider.sent[2][provider.sent[2].startIndex + 4], SFTPType.stat.rawValue)
        XCTAssertEqual(provider.sent[2].readString(at: 9), "/data/a.txt", "STAT body is the canonical path")
        var attrsBody = Data()
        attrsBody.appendUInt32(SFTPAttrFlags([.size, .permissions, .acmodtime]).rawValue)
        attrsBody.appendUInt64(1234)
        attrsBody.appendUInt32(0o100_644)
        attrsBody.appendUInt32(0) // atime
        attrsBody.appendUInt32(9_876) // mtime
        provider.feed(type: .attrs, requestId: 2, body: attrsBody)

        let attrs = try await task.value
        XCTAssertEqual(attrs.size, 1234)
        XCTAssertEqual(attrs.permissions, 0o100_644)
        XCTAssertEqual(attrs.mtime, 9_876)
    }

    func testReadProtocolOperation() async throws {
        let provider = MockChannelProvider()
        let client = SFTPClient(provider: provider)
        try await client.connect()
        let api: SFTPClientProtocol = client

        let task = Task { try await api.read("/data/a.txt", offset: 0, length: 5) }
        _ = try await waitForPacket(provider, count: 2, index: 1)
        feedRealpath(provider, requestId: 1, path: "/data/a.txt")

        // OPEN (id 2): verify flags = read (0x1).
        _ = try await waitForPacket(provider, count: 3, index: 2)
        XCTAssertEqual(provider.sent[2][provider.sent[2].startIndex + 4], SFTPType.open.rawValue)
        // OPEN body: string "/data/a.txt" (4+11) at 9, flags at 9+15.
        XCTAssertEqual(provider.sent[2].readUInt32(at: 24), SFTPOpenFlags([.read]).rawValue, "OPEN flags are read-only")
        var handleBody = Data()
        handleBody.appendString("file-handle-1")
        provider.feed(type: .handle, requestId: 2, body: handleBody)

        // READ (id 3): reply with 5 bytes of data.
        _ = try await waitForPacket(provider, count: 4, index: 3)
        XCTAssertEqual(provider.sent[3][provider.sent[3].startIndex + 4], SFTPType.read.rawValue)
        var dataBody = Data()
        dataBody.appendUInt32(5)
        dataBody.append(contentsOf: "hello".utf8)
        provider.feed(type: .data, requestId: 3, body: dataBody)

        // CLOSE (id 4): all requested bytes were delivered, no second READ.
        _ = try await waitForPacket(provider, count: 5, index: 4)
        XCTAssertEqual(provider.sent[4][provider.sent[4].startIndex + 4], SFTPType.close.rawValue)
        provider.feedStatus(requestId: 4, code: .success, message: "")

        let bytes = try await task.value
        XCTAssertEqual(String(decoding: bytes, as: UTF8.self), "hello")
    }

    func testWriteProtocolOperationWithTruncate() async throws {
        let provider = MockChannelProvider()
        let client = SFTPClient(provider: provider)
        try await client.connect()
        let api: SFTPClientProtocol = client

        let task = Task { try await api.write("/data/b.txt", data: Data("世界".utf8), truncate: true) }
        _ = try await waitForPacket(provider, count: 2, index: 1)
        feedRealpath(provider, requestId: 1, path: "/data/b.txt")

        // OPEN (id 2): flags = write | create | truncate (0x2 | 0x8 | 0x10 = 0x1A).
        // OPEN body: string "/data/b.txt" (4+11) at 9, flags at 9+15.
        _ = try await waitForPacket(provider, count: 3, index: 2)
        XCTAssertEqual(provider.sent[2][provider.sent[2].startIndex + 4], SFTPType.open.rawValue)
        XCTAssertEqual(provider.sent[2].readUInt32(at: 24), SFTPOpenFlags([.write, .create, .truncate]).rawValue)
        var handleBody = Data()
        handleBody.appendString("file-handle-2")
        provider.feed(type: .handle, requestId: 2, body: handleBody)

        // WRITE (id 3): body = handle string (4+13) + offset uint64 + data string (4+6).
        _ = try await waitForPacket(provider, count: 4, index: 3)
        XCTAssertEqual(provider.sent[3][provider.sent[3].startIndex + 4], SFTPType.write.rawValue)
        let body = provider.sent[3].subdata(in: 9..<provider.sent[3].count)
        XCTAssertEqual(body.readString(at: 0), "file-handle-2")
        XCTAssertEqual(body.readUInt64(at: 17), 0, "first WRITE is at offset 0")
        let payload = body.readBytes(6, at: 17 + 8 + 4)
        XCTAssertEqual(String(decoding: payload ?? Data(), as: UTF8.self), "世界", "UTF-8 payload preserved")
        provider.feedStatus(requestId: 3, code: .success, message: "")

        // CLOSE (id 4).
        _ = try await waitForPacket(provider, count: 5, index: 4)
        XCTAssertEqual(provider.sent[4][provider.sent[4].startIndex + 4], SFTPType.close.rawValue)
        provider.feedStatus(requestId: 4, code: .success, message: "")

        try await task.value
    }

    func testMkdirProtocolOperation() async throws {
        let provider = MockChannelProvider()
        let client = SFTPClient(provider: provider)
        try await client.connect()
        let api: SFTPClientProtocol = client

        let task = Task { try await api.mkdir("/data/newdir") }
        // mkdir sends SSH_FXP_MKDIR directly (no REALPATH), id 1.
        // body = string "/data/newdir" (4+12) + attrs (16 bytes).
        _ = try await waitForPacket(provider, count: 2, index: 1)
        XCTAssertEqual(provider.sent[1][provider.sent[1].startIndex + 4], SFTPType.mkdir.rawValue)
        let body = provider.sent[1].subdata(in: 9..<provider.sent[1].count)
        XCTAssertEqual(body.readString(at: 0), "/data/newdir")
        let attrs = SFTPClient.parseAttributes(body.readBytes(16, at: 16) ?? Data())
        XCTAssertEqual(attrs.permissions, 0o755, "mkdir requests 0o755")
        provider.feedStatus(requestId: 1, code: .success, message: "")

        try await task.value
    }

    func testRenameProtocolOperation() async throws {
        let provider = MockChannelProvider()
        let client = SFTPClient(provider: provider)
        try await client.connect()
        let api: SFTPClientProtocol = client

        let task = Task { try await api.rename("/data/old.txt", "/data/new.txt") }
        // body = string "/data/old.txt" (4+13) + string "/data/new.txt".
        _ = try await waitForPacket(provider, count: 2, index: 1)
        XCTAssertEqual(provider.sent[1][provider.sent[1].startIndex + 4], SFTPType.rename.rawValue)
        let body = provider.sent[1].subdata(in: 9..<provider.sent[1].count)
        XCTAssertEqual(body.readString(at: 0), "/data/old.txt")
        XCTAssertEqual(body.readString(at: 17), "/data/new.txt")
        provider.feedStatus(requestId: 1, code: .success, message: "")

        try await task.value
    }

    func testDeleteProtocolOperation() async throws {
        let provider = MockChannelProvider()
        let client = SFTPClient(provider: provider)
        try await client.connect()
        let api: SFTPClientProtocol = client

        let task = Task { try await api.delete("/data/gone.txt") }
        _ = try await waitForPacket(provider, count: 2, index: 1)
        XCTAssertEqual(provider.sent[1][provider.sent[1].startIndex + 4], SFTPType.remove.rawValue)
        XCTAssertEqual(provider.sent[1].readString(at: 9), "/data/gone.txt")
        provider.feedStatus(requestId: 1, code: .success, message: "")

        try await task.value
    }

    func testDeleteSurfacesServerStatusError() async throws {
        let provider = MockChannelProvider()
        let client = SFTPClient(provider: provider)
        try await client.connect()
        let api: SFTPClientProtocol = client

        let task = Task { try await api.delete("/data/nope.txt") }
        _ = try await waitForPacket(provider, count: 2, index: 1)
        provider.feedStatus(requestId: 1, code: .noSuchFile, message: "not found")

        do {
            try await task.value
            XCTFail("expected SFTPStatusError")
        } catch let error as SFTPStatusError {
            XCTAssertEqual(error.code, .noSuchFile)
        }
    }
}
