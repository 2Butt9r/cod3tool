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

    func testPairingDecisionRoundTrip() throws {
        let msg = WireMessage(
            type: .pairingDecision,
            deviceId: "comp-1",
            payload: .pairingDecision(PairingDecision(
                code: "123456", phoneId: "phone-1", action: .approved))
        )
        let decoded = try WireMessage.decode(try msg.encode())
        XCTAssertEqual(decoded.type, .pairingDecision)
        guard case .pairingDecision(let p) = decoded.payload else {
            return XCTFail("expected pairingDecision payload")
        }
        XCTAssertEqual(p.code, "123456")
        XCTAssertEqual(p.phoneId, "phone-1")
        XCTAssertEqual(p.action, .approved)
    }

    func testPairingDecisionRejectedRoundTrip() throws {
        let msg = WireMessage(
            type: .pairingDecision,
            deviceId: "comp-1",
            payload: .pairingDecision(PairingDecision(
                code: "654321", phoneId: "phone-2", action: .rejected))
        )
        let decoded = try WireMessage.decode(try msg.encode())
        guard case .pairingDecision(let p) = decoded.payload else {
            return XCTFail("expected pairingDecision payload")
        }
        XCTAssertEqual(p.action, .rejected)
    }

    func testComputersPayloadRoundTrip() throws {
        let msg = WireMessage(
            type: .computers,
            deviceId: "phone-1",
            payload: .computers(ComputersPayload(computers: [
                ComputerInfo(deviceId: "comp-1", name: "MacBook", online: true),
                ComputerInfo(deviceId: "comp-2", name: "Desktop", online: false),
            ]))
        )
        let decoded = try WireMessage.decode(try msg.encode())
        XCTAssertEqual(decoded.type, .computers)
        guard case .computers(let p) = decoded.payload else {
            return XCTFail("expected computers payload")
        }
        XCTAssertEqual(p.computers.count, 2)
        XCTAssertEqual(p.computers[0].deviceId, "comp-1")
        XCTAssertEqual(p.computers[0].name, "MacBook")
        XCTAssertTrue(p.computers[0].online)
        XCTAssertEqual(p.computers[1].deviceId, "comp-2")
        XCTAssertFalse(p.computers[1].online)
    }

    func testRegisterWithHostKeyRoundTrip() throws {
        let msg = WireMessage(
            type: .register,
            deviceId: "comp-1",
            payload: .register(Register(
                name: "MacBook", os: "macOS", version: "1.0",
                hostKey: "ssh-ed25519 AAAA... agent"))
        )
        let decoded = try WireMessage.decode(try msg.encode())
        guard case .register(let p) = decoded.payload else {
            return XCTFail("expected register payload")
        }
        XCTAssertEqual(p.name, "MacBook")
        XCTAssertEqual(p.hostKey, "ssh-ed25519 AAAA... agent")
    }

    func testRegisterWithoutHostKeyRoundTrip() throws {
        let msg = WireMessage(
            type: .register,
            deviceId: "comp-1",
            payload: .register(Register(name: "PC", os: "Windows", version: "1.0"))
        )
        let decoded = try WireMessage.decode(try msg.encode())
        guard case .register(let p) = decoded.payload else {
            return XCTFail("expected register payload")
        }
        XCTAssertNil(p.hostKey)
    }

    func testPairingStatusWithTokenRoundTrip() throws {
        let msg = WireMessage(
            type: .pairingStatus,
            deviceId: "comp-1",
            payload: .pairingStatus(PairingStatus(
                code: "123456", phoneId: "phone-1",
                action: .approved, pairingToken: "tok-abc"))
        )
        let decoded = try WireMessage.decode(try msg.encode())
        guard case .pairingStatus(let p) = decoded.payload else {
            return XCTFail("expected pairingStatus payload")
        }
        XCTAssertEqual(p.action, .approved)
        XCTAssertEqual(p.pairingToken, "tok-abc")
    }

    func testPairingStatusRequestedNoToken() throws {
        let msg = WireMessage(
            type: .pairingStatus,
            deviceId: "comp-1",
            payload: .pairingStatus(PairingStatus(
                code: "123456", phoneId: "phone-1", action: .requested))
        )
        let decoded = try WireMessage.decode(try msg.encode())
        guard case .pairingStatus(let p) = decoded.payload else {
            return XCTFail("expected pairingStatus payload")
        }
        XCTAssertEqual(p.action, .requested)
        XCTAssertNil(p.pairingToken)
    }

    func testComputersPayloadEncodesOnlyItsCase() throws {
        let msg = WireMessage(
            type: .computers,
            deviceId: "phone-1",
            payload: .computers(ComputersPayload(computers: [
                ComputerInfo(deviceId: "c1", name: "Mac", online: true)
            ]))
        )
        let json = try JSONSerialization.jsonObject(with: try msg.encode()) as! [String: Any]
        let payload = json["payload"] as! [String: Any]
        XCTAssertNotNil(payload["computers"])
        XCTAssertNil(payload["pairingRequest"])
        XCTAssertNil(payload["error"])
        XCTAssertEqual(json["type"] as? String, "computers")
    }

    func testDecodeGoServerFormatPairingDecision() throws {
        let raw = """
        {"type":"pairingDecision","deviceId":"comp-1","payload":{"pairingDecision":{"code":"123456","phoneId":"phone-1","action":"approved"}}}
        """
        let decoded = try WireMessage.decode(Data(raw.utf8))
        XCTAssertEqual(decoded.type, .pairingDecision)
        guard case .pairingDecision(let p) = decoded.payload else {
            return XCTFail("expected pairingDecision payload")
        }
        XCTAssertEqual(p.action, .approved)
    }

    func testDecodeGoServerFormatComputers() throws {
        let raw = """
        {"type":"computers","deviceId":"phone-1","payload":{"computers":{"computers":[{"deviceId":"c1","name":"Mac","online":true}]}}}
        """
        let decoded = try WireMessage.decode(Data(raw.utf8))
        XCTAssertEqual(decoded.type, .computers)
        guard case .computers(let p) = decoded.payload else {
            return XCTFail("expected computers payload")
        }
        XCTAssertEqual(p.computers.count, 1)
        XCTAssertEqual(p.computers[0].name, "Mac")
    }

    func testDecodeGoServerFormatRegisterWithHostKey() throws {
        let raw = """
        {"type":"register","deviceId":"comp-1","payload":{"register":{"name":"Mac","os":"macOS","version":"1.0","hostKey":"ssh-ed25519 AAAA"}}}
        """
        let decoded = try WireMessage.decode(Data(raw.utf8))
        XCTAssertEqual(decoded.type, .register)
        guard case .register(let p) = decoded.payload else {
            return XCTFail("expected register payload")
        }
        XCTAssertEqual(p.hostKey, "ssh-ed25519 AAAA")
    }
}
