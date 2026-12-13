// ProtocolTests.swift
// Round-trip and decoding tests for the wire protocol.

import XCTest
@testable import Cod3ToolCore

final class ProtocolTests: XCTestCase {
    func testWireMessageRoundTripPairingRequest() throws {
        let msg = WireMessage(
            type: .pairingRequest,
            deviceId: "phone-1",
            payload: .pairingRequest(PairingRequest(phoneId: "phone-1", code: "123456"))
        )
        let data = try msg.encode()
        let decoded = try WireMessage.decode(data)
        XCTAssertEqual(decoded.type, .pairingRequest)
        XCTAssertEqual(decoded.deviceId, "phone-1")
        guard case .pairingRequest(let p) = decoded.payload else {
            return XCTFail("expected pairingRequest payload")
        }
        XCTAssertEqual(p.code, "123456")
        XCTAssertEqual(p.phoneId, "phone-1")
    }

    func testWireMessageRoundTripPairingResponseSuccess() throws {
        let msg = WireMessage(
            type: .pairingResponse,
            deviceId: "phone-1",
            payload: .pairingResponse(PairingResponse(
                ok: true, pairingToken: "tok", computerDeviceId: "comp-9", reason: nil))
        )
        let data = try msg.encode()
        let decoded = try WireMessage.decode(data)
        guard case .pairingResponse(let p) = decoded.payload else {
            return XCTFail("expected pairingResponse payload")
        }
        XCTAssertTrue(p.ok)
        XCTAssertEqual(p.pairingToken, "tok")
        XCTAssertEqual(p.computerDeviceId, "comp-9")
    }

    func testPayloadEncodesOnlyItsCase() throws {
        let msg = WireMessage(
            type: .status,
            deviceId: "phone-1",
            payload: .status(Status(computerDeviceId: "c1", online: true, name: "Mac"))
        )
        let json = try JSONSerialization.jsonObject(with: try msg.encode()) as! [String: Any]
        // The payload must NOT contain keys for other cases.
        let payload = json["payload"] as! [String: Any]
        XCTAssertNotNil(payload["status"])
        XCTAssertNil(payload["pairingRequest"])
        XCTAssertNil(payload["error"])
        XCTAssertEqual(json["type"] as? String, "status")
    }

    func testDecodeUnknownTypeThrows() throws {
        let raw = """
        {"type":"bogus","deviceId":"x","payload":{}}
        """
        XCTAssertThrowsError(try WireMessage.decode(Data(raw.utf8)))
    }

    func testErrorPayloadRoundTrip() throws {
        let msg = WireMessage(
            type: .error,
            deviceId: "phone-1",
            payload: .error(ErrorPayload(code: 404, message: "not found"))
        )
        let decoded = try WireMessage.decode(try msg.encode())
        guard case .error(let e) = decoded.payload else {
            return XCTFail("expected error payload")
        }
        XCTAssertEqual(e.code, 404)
        XCTAssertEqual(e.message, "not found")
    }
}
