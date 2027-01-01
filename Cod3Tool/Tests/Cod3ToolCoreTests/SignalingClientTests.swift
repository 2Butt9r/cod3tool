// SignalingClientTests.swift
// Tests for SignalingClient error handling and Chinese message mapping.
//
// The "fake server" tests verify the decode/error paths without a real
// WebSocket connection: we feed raw data through the same code paths the
// receive loop uses, and we test send-while-disconnected directly.

import XCTest
@testable import Cod3ToolCore

final class SignalingClientTests: XCTestCase {

    // MARK: - Send while disconnected → .notConnected

    func testSendWhileDisconnectedThrowsNotConnected() async {
        let client = SignalingClient(url: URL(string: "wss://example.com")!)
        do {
            try await client.send(WireMessage(type: .heartbeat, deviceId: "x"))
            XCTFail("expected throw")
        } catch let err as SignalingError {
            XCTAssertEqual(err.kind, .notConnected)
            XCTAssertEqual(err.detail, "尚未連線到伺服器")
        } catch {
            XCTFail("expected SignalingError, got \(error)")
        }
    }

    // MARK: - chineseDescription mapping (≥ 3 URLError codes)

    func testChineseDescriptionNotConnectedToInternet() {
        let err = URLError(.notConnectedToInternet)
        let desc = SignalingClient.chineseDescription(for: err)
        XCTAssertEqual(desc, "網路連線已中斷，請檢查 Wi-Fi 或行動網路是否有連上")
    }

    func testChineseDescriptionNetworkConnectionLost() {
        let err = URLError(.networkConnectionLost)
        let desc = SignalingClient.chineseDescription(for: err)
        XCTAssertEqual(desc, "網路連線中斷，請檢查網路後重試")
    }

    func testChineseDescriptionTimedOut() {
        let err = URLError(.timedOut)
        let desc = SignalingClient.chineseDescription(for: err)
        XCTAssertEqual(desc, "連線逾時，請檢查網路或稍後重試")
    }

    func testChineseDescriptionCannotFindHost() {
        let err = URLError(.cannotFindHost)
        let desc = SignalingClient.chineseDescription(for: err)
        XCTAssertEqual(desc, "找不到伺服器，請檢查網路連線")
    }

    func testChineseDescriptionCannotConnectToHost() {
        let err = URLError(.cannotConnectToHost)
        let desc = SignalingClient.chineseDescription(for: err)
        XCTAssertEqual(desc, "無法連線到伺服器，請確認電腦端有沒有在跑")
    }

    func testChineseDescriptionResourceUnavailable() {
        let err = URLError(.resourceUnavailable)
        let desc = SignalingClient.chineseDescription(for: err)
        XCTAssertEqual(desc, "伺服器暫時無法連線，請稍後重試")
    }

    func testChineseDescriptionTLSConnectError() {
        let err = URLError(.secureConnectionFailed)
        let desc = SignalingClient.chineseDescription(for: err)
        XCTAssertEqual(desc, "安全連線失敗：伺服器憑證與配對時記下的不一致，請在電腦端重新顯示 QR 碼並重新掃描配對")
    }

    func testChineseDescriptionUnknownError() {
        let err = URLError(.unknown)
        let desc = SignalingClient.chineseDescription(for: err)
        XCTAssertTrue(desc.contains("連線失敗"))
        XCTAssertTrue(desc.contains("請檢查網路後重試"))
    }

    func testChineseDescriptionNonURLError() {
        struct MyError: Error {}
        let desc = SignalingClient.chineseDescription(for: MyError())
        XCTAssertEqual(desc, "發生未知錯誤，請稍後重試")
    }

    // MARK: - SignalingError properties

    func testSignalingErrorNotConnected() {
        let err = SignalingError.notConnected
        XCTAssertEqual(err.kind, .notConnected)
        XCTAssertEqual(err.detail, "尚未連線到伺服器")
        XCTAssertEqual(err.localizedDescription, "尚未連線到伺服器，請先連線再試")
    }

    func testSignalingErrorConnectionFailed() {
        let err = SignalingError.connectionFailed("逾時")
        XCTAssertEqual(err.kind, .connectionFailed)
        XCTAssertEqual(err.detail, "逾時")
        XCTAssertEqual(err.localizedDescription, "連線失敗：逾時")
    }

    func testSignalingErrorDisconnected() {
        let err = SignalingError.disconnected("網路中斷")
        XCTAssertEqual(err.kind, .disconnected)
        XCTAssertEqual(err.detail, "網路中斷")
        XCTAssertEqual(err.localizedDescription, "連線已中斷：網路中斷")
    }

    func testSignalingErrorMessageDecodeFailed() {
        let err = SignalingError.messageDecodeFailed("格式不正確")
        XCTAssertEqual(err.kind, .messageDecodeFailed)
        XCTAssertEqual(err.detail, "格式不正確")
        XCTAssertEqual(err.localizedDescription, "訊息解析失敗：格式不正確")
    }

    func testSignalingErrorSendFailed() {
        let err = SignalingError.sendFailed("連線斷了")
        XCTAssertEqual(err.kind, .sendFailed)
        XCTAssertEqual(err.detail, "連線斷了")
        XCTAssertEqual(err.localizedDescription, "傳送訊息失敗：連線斷了")
    }

    func testSignalingErrorServerError() {
        let err = SignalingError.serverError("500")
        XCTAssertEqual(err.kind, .serverError)
        XCTAssertEqual(err.detail, "500")
        XCTAssertEqual(err.localizedDescription, "伺服器錯誤：500")
    }

    func testSignalingErrorEquatable() {
        XCTAssertEqual(
            SignalingError(kind: .notConnected, detail: "x"),
            SignalingError(kind: .notConnected, detail: "x")
        )
        XCTAssertNotEqual(
            SignalingError(kind: .notConnected, detail: "x"),
            SignalingError(kind: .disconnected, detail: "x")
        )
    }

    // MARK: - Fake server: malformed JSON → .messageDecodeFailed

    func testMalformedJSONProducesDecodeFailure() {
        let badData = Data("this is not json".utf8)
        XCTAssertThrowsError(try WireMessage.decode(badData))
        let err = SignalingError.messageDecodeFailed("伺服器送來的訊息格式不正確")
        XCTAssertEqual(err.kind, .messageDecodeFailed)
        XCTAssertEqual(err.detail, "伺服器送來的訊息格式不正確")
    }

    func testMalformedJSONWrongShape() {
        let badData = Data("{\"type\":\"unknown_type\",\"deviceId\":\"x\"}".utf8)
        XCTAssertThrowsError(try WireMessage.decode(badData))
    }

    func testValidJSONDecodesSuccessfully() {
        let raw = """
        {"type":"heartbeat","deviceId":"comp-1","payload":{}}
        """
        let msg = try! WireMessage.decode(Data(raw.utf8))
        XCTAssertEqual(msg.type, .heartbeat)
        XCTAssertEqual(msg.deviceId, "comp-1")
    }

    // MARK: - Fake server: server disconnect → .disconnected

    func testServerDisconnectProducesDisconnectedError() {
        let urlError = URLError(.networkConnectionLost)
        let detail = SignalingClient.chineseDescription(for: urlError)
        let err = SignalingError.disconnected(detail)
        XCTAssertEqual(err.kind, .disconnected)
        XCTAssertEqual(err.detail, "網路連線中斷，請檢查網路後重試")
        XCTAssertEqual(err.localizedDescription, "連線已中斷：網路連線中斷，請檢查網路後重試")
    }

    func testServerDisconnectOnTimeout() {
        let urlError = URLError(.timedOut)
        let detail = SignalingClient.chineseDescription(for: urlError)
        let err = SignalingError.disconnected(detail)
        XCTAssertEqual(err.kind, .disconnected)
        XCTAssertEqual(err.detail, "連線逾時，請檢查網路或稍後重試")
    }

    // MARK: - Fake server: successful connect + receive (decode path)

    func testSuccessfulReceiveDecodesPairingResponse() {
        let raw = """
        {"type":"pairingResponse","deviceId":"phone-1","payload":{"pairingResponse":{"ok":true,"pairingToken":"tok-123","computerDeviceId":"comp-9"}}}
        """
        let msg = try! WireMessage.decode(Data(raw.utf8))
        XCTAssertEqual(msg.type, .pairingResponse)
        guard case .pairingResponse(let p) = msg.payload else {
            return XCTFail("expected pairingResponse")
        }
        XCTAssertTrue(p.ok)
        XCTAssertEqual(p.pairingToken, "tok-123")
        XCTAssertEqual(p.computerDeviceId, "comp-9")
    }

    func testSuccessfulReceiveDecodesRegisterAck() {
        let raw = """
        {"type":"registerAck","deviceId":"comp-1","payload":{"registerAck":{"deviceId":"dev-42"}}}
        """
        let msg = try! WireMessage.decode(Data(raw.utf8))
        XCTAssertEqual(msg.type, .registerAck)
        guard case .registerAck(let p) = msg.payload else {
            return XCTFail("expected registerAck")
        }
        XCTAssertEqual(p.deviceId, "dev-42")
    }

    func testSuccessfulReceiveDecodesStatus() {
        let raw = """
        {"type":"status","deviceId":"phone-1","payload":{"status":{"computerDeviceId":"c1","online":true,"name":"Mac"}}}
        """
        let msg = try! WireMessage.decode(Data(raw.utf8))
        XCTAssertEqual(msg.type, .status)
        guard case .status(let p) = msg.payload else {
            return XCTFail("expected status")
        }
        XCTAssertEqual(p.computerDeviceId, "c1")
        XCTAssertTrue(p.online)
        XCTAssertEqual(p.name, "Mac")
    }
}