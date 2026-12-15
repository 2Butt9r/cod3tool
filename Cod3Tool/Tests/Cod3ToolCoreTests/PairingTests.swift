// PairingTests.swift
// Tests for pairing code generation, token generation, and QR payload
// round-trips.

import XCTest
@testable import Cod3ToolCore

final class PairingTests: XCTestCase {
    func testCodeIsSixDigits() {
        for _ in 0..<50 {
            let code = Pairing.makeCode()
            XCTAssertEqual(code.count, 6)
            XCTAssertTrue(code.allSatisfy(\.isNumber))
        }
    }

    func testTokenIsBase64urlAndStableLength() {
        let token = Pairing.makeToken()
        // 32 bytes -> 43 base64url chars (no padding).
        XCTAssertEqual(token.count, 43)
        // base64url alphabet only.
        XCTAssertTrue(token.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
    }

    func testQRPayloadRoundTrip() {
        let host = "wss://relay.example.com:18443"
        let code = "123456"
        let payload = Pairing.qrPayload(code: code, host: host)
        XCTAssertTrue(payload.hasPrefix("cod3tool://pair?"))

        guard let parsed = Pairing.parseQRPayload(payload) else {
            return XCTFail("failed to parse QR payload")
        }
        XCTAssertEqual(parsed.code, code)
        XCTAssertEqual(parsed.host, host)
    }

    func testParseQRPayloadAcceptsHostField() {
        // The agent emits `host=` (DECISIONS.md §17); the value may contain
        // base64 characters such as +, / and =.
        let payload = "cod3tool://pair?code=654321&host=AAA+BBB%2FCCC%3D%3D"
        guard let parsed = Pairing.parseQRPayload(payload) else {
            return XCTFail("failed to parse host QR payload")
        }
        XCTAssertEqual(parsed.code, "654321")
        XCTAssertEqual(parsed.host, "AAA+BBB/CCC==")
    }

    func testParseQRPayloadAcceptsLegacyRelayField() {
        let payload = "cod3tool://pair?code=654321&relay=wss%3A%2F%2Frelay.example.com%3A18443"
        guard let parsed = Pairing.parseQRPayload(payload) else {
            return XCTFail("failed to parse legacy QR payload")
        }
        XCTAssertEqual(parsed.code, "654321")
        XCTAssertEqual(parsed.host, "wss://relay.example.com:18443")
    }

    func testParseQRPayloadMissingCode() {
        XCTAssertNil(Pairing.parseQRPayload("cod3tool://pair?host=foo"))
        XCTAssertNil(Pairing.parseQRPayload("cod3tool://pair?code="))
    }

    func testIsValidCode() {
        XCTAssertTrue(Pairing.isValidCode("123456"))
        XCTAssertTrue(Pairing.isValidCode("000000"))
        XCTAssertFalse(Pairing.isValidCode("12345"))
        XCTAssertFalse(Pairing.isValidCode("1234567"))
        XCTAssertFalse(Pairing.isValidCode("12345a"))
        XCTAssertFalse(Pairing.isValidCode(""))
    }

    func testChineseReasonMapping() {
        XCTAssertEqual(Pairing.chineseReason(for: .init(ok: true)), "配對成功")
        XCTAssertEqual(
            Pairing.chineseReason(for: .init(ok: false, reason: "rejected")),
            "電腦端已拒絕配對，請在電腦上重新允許")
        XCTAssertEqual(
            Pairing.chineseReason(for: .init(ok: false, reason: "code not found or expired")),
            "配對碼不存在或已過期，請重新掃碼或輸入")
        XCTAssertEqual(
            Pairing.chineseReason(for: .init(ok: false, reason: "too many attempts")),
            "嘗試次數過多，請在電腦端重新產生配對碼")
        XCTAssertEqual(
            Pairing.chineseReason(for: .init(ok: false, reason: "pairing timed out")),
            "等待配對結果逾時，請重試")
        XCTAssertEqual(
            Pairing.chineseReason(for: .init(ok: false, reason: "weird")),
            "配對失敗：weird")
        XCTAssertEqual(
            Pairing.chineseReason(for: .init(ok: false)),
            "配對失敗，請重試")
    }

    func testParseQRPayloadRejectsForeignScheme() {
        XCTAssertNil(Pairing.parseQRPayload("https://evil.com/pair?code=123456"))
        XCTAssertNil(Pairing.parseQRPayload("nonsense"))
    }

    func testParseQRPayloadRejectsMissingFields() {
        // scheme+host right, but no code/relay.
        XCTAssertNil(Pairing.parseQRPayload("cod3tool://pair?foo=bar"))
    }
}
