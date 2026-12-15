// EndpointTests.swift
// Tests for the fixed public endpoint constants.

import XCTest
@testable import Cod3ToolCore

final class EndpointTests: XCTestCase {
    func testSignalingBaseURLIsWSS() {
        let url = Cod3ToolEndpoint.signalingBaseURL
        XCTAssertEqual(url.scheme, "wss")
        XCTAssertEqual(url.host, "chung-cht1.taiwanfrp.me")
        XCTAssertEqual(url.port, 18443)
    }

    func testSignalingURLAppendsWsPath() {
        let url = Cod3ToolEndpoint.signalingURL
        XCTAssertEqual(url.absoluteString, "wss://chung-cht1.taiwanfrp.me:18443/ws")
    }

    func testRelayURLIncludesToken() {
        let url = Cod3ToolEndpoint.relayURL(token: "abc123")
        XCTAssertEqual(url.absoluteString, "wss://chung-cht1.taiwanfrp.me:18443/relay?token=abc123")
    }

    func testEndpointDoesNotContainHomeIP() {
        // The rules say: never hardcode the author's home IP.
        let s = Cod3ToolEndpoint.signalingBaseURL.absoluteString
        XCTAssertFalse(s.contains("192.168."))
        XCTAssertFalse(s.contains("10."))
        XCTAssertFalse(s.contains("172.16."))
        XCTAssertFalse(s.contains("127.0.0.1"))
    }
}
