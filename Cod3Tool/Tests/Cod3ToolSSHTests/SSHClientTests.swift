//
//  SSHClientTests.swift
//  Cod3ToolSSH
//
//  Pure unit tests for the ed25519 PEM parsing and value types in
//  SSHClient.swift. No network, no local server — safe for Linux CI.
//
//  The test keys below are fixed, generated, throwaway keys (secret
//  half = 32 bytes of 0x01). They are NOT real account keys and are
//  safe to commit.

import XCTest
import Crypto
import Cod3ToolCore
@testable import Cod3ToolSSH

private let expectedSecretHex = String(repeating: "01", count: 32)

/// Fixed OpenSSH-format ed25519 private key (secret = 32 × 0x01).
/// Hand-built from the openssh-key-v1 layout so the parser output is
/// deterministic: checkint 0x12345677, key type "ssh-ed25519",
/// pubkey 32 × 0x42, secret 64 bytes (secret || pubkey), empty comment.
private let opensshKeyPEM = """
-----BEGIN OPENSSH PRIVATE KEY-----
b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW
QyNTUxOQAAACBCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQgAAAIgSNFZ3EjRW
dwAAAAtzc2gtZWQyNTUxOQAAACBCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQg
AAAEABAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAUJCQkJCQkJCQkJCQkJCQkJCQkJC
QkJCQkJCQkJCQkJCAAAAAAECAwQF
-----END OPENSSH PRIVATE KEY-----
"""

/// Fixed PKCS#8 ed25519 private key (secret = 32 × 0x01):
/// SEQUENCE { INTEGER 0, SEQUENCE { OID 1.3.101.112, NULL },
///            OCTET STRING { OCTET STRING { 32 × 0x01 } } }
private let pkcs8KeyPEM = """
-----BEGIN PRIVATE KEY-----
MDACAQAwBwYDK2VwBQAEIgQgAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=
-----END PRIVATE KEY-----
"""

final class SSHClientTests: XCTestCase {
    // MARK: - ed25519 PEM parsing

    func testParseOpenSSHFormatYieldsExpected32ByteKey() throws {
        let key = try SSHClient.parseEd25519RawKey(pem: opensshKeyPEM)
        let raw = key.rawRepresentation
        XCTAssertEqual(raw.count, 32)
        XCTAssertEqual(raw.map { String(format: "%02x", $0) }.joined(), expectedSecretHex)
    }

    func testParsePKCS8FormatYieldsExpected32ByteKey() throws {
        let key = try SSHClient.parseEd25519RawKey(pem: pkcs8KeyPEM)
        let raw = key.rawRepresentation
        XCTAssertEqual(raw.count, 32)
        XCTAssertEqual(raw.map { String(format: "%02x", $0) }.joined(), expectedSecretHex)
    }

    func testParseOpenSSHAndPKCS8Agree() throws {
        let a = try SSHClient.parseEd25519RawKey(pem: opensshKeyPEM)
        let b = try SSHClient.parseEd25519RawKey(pem: pkcs8KeyPEM)
        let rawA = a.rawRepresentation
        let rawB = b.rawRepresentation
        XCTAssertEqual(rawA, rawB)
    }

    func testGarbageInputThrows() {
        XCTAssertThrowsError(try SSHClient.parseEd25519Key(pem: "not a pem at all"))
        XCTAssertThrowsError(try SSHClient.parseEd25519Key(pem: ""))
    }

    func testMissingHeaderThrows() {
        // Valid base64 body but no BEGIN/END markers.
        let body = "MDACAQAwBwYDK2VwBQAEIgQgAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE="
        XCTAssertThrowsError(try SSHClient.parseEd25519Key(pem: body))
        // BEGIN without END.
        XCTAssertThrowsError(try SSHClient.parseEd25519Key(
            pem: "-----BEGIN OPENSSH PRIVATE KEY-----\n\(body)\n"))
    }

    func testWrongKeyMaterialThrows() {
        // PKCS#8 header but the body is not a valid ed25519 PKCS#8 structure.
        let bad = """
        -----BEGIN PRIVATE KEY-----
        \(Data([0x30, 0x03, 0x02, 0x01, 0x00]).base64EncodedString())
        -----END PRIVATE KEY-----
        """
        XCTAssertThrowsError(try SSHClient.parseEd25519Key(pem: bad))

        // OpenSSH header with a body that fails the magic check.
        let badOpenSSH = """
        -----BEGIN OPENSSH PRIVATE KEY-----
        \(Data(repeating: 0x00, count: 64).base64EncodedString())
        -----END OPENSSH PRIVATE KEY-----
        """
        XCTAssertThrowsError(try SSHClient.parseEd25519Key(pem: badOpenSSH))
    }

    func testInvalidBase64CharactersThrow() {
        let bad = """
        -----BEGIN PRIVATE KEY-----
        not base64 !!
        -----END PRIVATE KEY-----
        """
        XCTAssertThrowsError(try SSHClient.parseEd25519Key(pem: bad))
    }

    func testSSHClientInitRejectsBadKey() {
        // SSHClient.init parses the key eagerly; a bad PEM must throw
        // keyParseFailed without touching the transport.
        let credentials = SSHCredentials(username: "u", privateKeyPEM: "garbage")
        XCTAssertThrowsError(
            try SSHClient(transport: InMemoryTransport(), credentials: credentials)
        ) { error in
            guard case SSHClient.SSHClientError.keyParseFailed = error else {
                return XCTFail("expected keyParseFailed, got \(error)")
            }
        }
    }

    // MARK: - SSHExecResult

    func testSSHExecResultConstruction() {
        let out = Data([0x01, 0x02, 0x03])
        let err = Data([0x04])
        let result = SSHExecResult(exitCode: 7, stdout: out, stderr: err)
        XCTAssertEqual(result.exitCode, 7)
        XCTAssertEqual(result.stdout, out)
        XCTAssertEqual(result.stderr, err)
    }

    func testSSHExecResultIsSendable() {
        let result = SSHExecResult(exitCode: -1, stdout: Data(), stderr: Data())
        let captured = { @Sendable () -> SSHExecResult in result }()
        XCTAssertEqual(captured.exitCode, -1)
    }

    func testSSHCredentialsIsSendable() {
        let creds = SSHCredentials(username: "u", privateKeyPEM: pkcs8KeyPEM)
        let captured = { @Sendable () -> SSHCredentials in creds }()
        XCTAssertEqual(captured.username, "u")
        XCTAssertEqual(captured.privateKeyPEM, pkcs8KeyPEM)
    }

    // MARK: - Host key policy

    func testHostKeyPolicyCasesAreSendable() {
        let policies: [SSHClient.SSHHostKeyPolicy] = [.trustOnFirstUse, .reject]
        let captured = { @Sendable () -> [SSHClient.SSHHostKeyPolicy] in policies }()
        XCTAssertEqual(captured.count, 2)
    }
}

// MARK: - Minimal in-memory Transport (no network)

/// The smallest possible `Transport` implementation, only used so that
/// `SSHClient.init` has a value to hold. Never connected.
private final class InMemoryTransport: Transport, @unchecked Sendable {
    var onChunk: ((Data) -> Void)?
    func connect() async throws {}
    func send(_ data: Data) async throws {}
    func close() async {}
}
