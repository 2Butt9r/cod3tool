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
        let relay = URL(string: "wss://relay.example.com:18443")!
        let code = "123456"
        let payload = Pairing.qrPayload(code: code, relayBaseURL: relay)
        XCTAssertTrue(payload.hasPrefix("cod3tool://pair?"))

        guard let parsed = Pairing.parseQRPayload(payload) else {
            return XCTFail("failed to parse QR payload")
        }
        XCTAssertEqual(parsed.code, code)
        XCTAssertEqual(parsed.relayBaseURL, relay)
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
