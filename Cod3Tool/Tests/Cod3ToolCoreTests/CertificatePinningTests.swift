// CertificatePinningTests.swift
// QR fingerprint pinning (DECISIONS section 19): SHA-256 vectors,
// fingerprint normalization, QR fp= round-trip, fail-closed matching.

import XCTest
@testable import Cod3ToolCore

final class CertificatePinningTests: XCTestCase {
    func testSHA256KnownVectors() {
        // SHA-256("") and SHA-256("abc"), base64url without padding.
        XCTAssertEqual(
            CertificatePinning.fingerprint(ofCertificateDER: Data()),
            "47DEQpj8HBSa-_TImW-5JCeuQeRkm5NMpJWZG3hSuFU"
        )
        XCTAssertEqual(
            CertificatePinning.fingerprint(ofCertificateDER: Data("abc".utf8)),
            "ungWv48Bz-pBQUDeXa4iI7ADYaOWF3qctBD_YfIAFa0"
        )
    }

    func testNormalizeAcceptsHexAndBase64() {
        let hex = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        let colonHex = "BA:78:16:BF:8F:01:CF:EA:41:41:40:DE:5D:AE:22:23:"
            + "B0:03:61:A3:96:17:7A:9C:B4:10:FF:61:F2:00:15:AD"
        let expected = "ungWv48Bz-pBQUDeXa4iI7ADYaOWF3qctBD_YfIAFa0"
        XCTAssertEqual(CertificatePinning.normalize(hex), expected)
        XCTAssertEqual(CertificatePinning.normalize(colonHex), expected)
        XCTAssertEqual(CertificatePinning.normalize(expected), expected)
        XCTAssertEqual(
            CertificatePinning.normalize("ungWv48Bz+pBQUDeXa4iI7ADYaOWF3qctBD/YfIAFa0="),
            expected
        )
    }

    func testNormalizeRejectsGarbage() {
        XCTAssertNil(CertificatePinning.normalize(""))
        XCTAssertNil(CertificatePinning.normalize("not a fingerprint"))
        XCTAssertNil(CertificatePinning.normalize("abcd"))
    }

    func testMatchesFailsClosed() {
        let der = Data("abc".utf8)
        XCTAssertTrue(CertificatePinning.matches(
            certificateDER: der,
            pin: "ungWv48Bz-pBQUDeXa4iI7ADYaOWF3qctBD_YfIAFa0"
        ))
        XCTAssertFalse(CertificatePinning.matches(
            certificateDER: der,
            pin: "47DEQpj8HBSa-_TImW-5JCeuQeRkm5NMpJWZG3hSuFU"
        ))
        XCTAssertFalse(CertificatePinning.matches(certificateDER: der, pin: "garbage"))
        XCTAssertFalse(CertificatePinning.matches(certificateDER: der, pin: ""))
    }

    func testQRPayloadCarriesFingerprint() {
        let fp = "ungWv48Bz-pBQUDeXa4iI7ADYaOWF3qctBD_YfIAFa0"
        let payload = Pairing.qrPayload(code: "123456", host: "ssh-ed25519 AAAA", fingerprint: fp)
        let info = Pairing.parseQRPayload(payload)
        XCTAssertEqual(info?.code, "123456")
        XCTAssertEqual(info?.certFingerprint, fp)
        // Old QR codes without fp= still parse (pin stays nil).
        let legacy = Pairing.parseQRPayload("cod3tool://pair?code=123456&host=x")
        XCTAssertEqual(legacy?.code, "123456")
        XCTAssertNil(legacy?.certFingerprint)
    }
}
