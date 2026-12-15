// ConnectionManager.swift
// Phone-side orchestration: open signaling, request pairing with a scanned
// code, wait for the pairing response, then hand the relay token back to the
// app so it can open the relay channel.
//
// The manager is an actor. It owns the signaling connection for the duration
// of a pairing attempt.

import Foundation

public struct PairingResult: Sendable {
    public let ok: Bool
    public let pairingToken: String?
    public let computerDeviceId: String?
    public let reason: String?

    public init(ok: Bool, pairingToken: String? = nil,
                computerDeviceId: String? = nil, reason: String? = nil) {
        self.ok = ok
        self.pairingToken = pairingToken
        self.computerDeviceId = computerDeviceId
        self.reason = reason
    }
}

public actor ConnectionManager {
    private let signalingURL: URL
    private let phoneId: String
    private var signaling: SignalingClient?
    private var pairingContinuation: CheckedContinuation<WireMessage.Payload?, Never>?
    private var pairingFailed = false

    public init(signalingURL: URL, phoneId: String) {
        self.signalingURL = signalingURL
        self.phoneId = phoneId
    }

    /// Attempt to pair with the given 6-digit code.
    public func pair(code: String, timeout: TimeInterval = 15) async -> PairingResult {
        let client = SignalingClient(url: signalingURL)
        self.signaling = client
        pairingFailed = false

        await client.onEvent = { [weak self] event in
            Task { await self?.handleEvent(event) }
        }
        await client.connect()

        do {
            try await client.send(WireMessage(
                type: .pairingRequest,
                deviceId: phoneId,
                payload: .pairingRequest(PairingRequest(phoneId: phoneId, code: code))
            ))
        } catch {
            await client.close()
            self.signaling = nil
            return PairingResult(ok: false, reason: error.localizedDescription)
        }

        // Race the pairing response against a timeout.
        let payload: WireMessage.Payload? = await withTaskGroup(of: WireMessage.Payload?.self) { group in
            group.addTask { [weak self] in
                await self?.awaitPairingResponse()
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                return nil  // timeout sentinel
            }
            let first = await group.next()!
            group.cancelAll()
            return first
        }

        await client.close()
        self.signaling = nil

        guard let payload else {
            return PairingResult(ok: false, reason: "pairing timed out")
        }
        if case .pairingResponse(let r) = payload {
            return PairingResult(ok: r.ok, pairingToken: r.pairingToken,
                                 computerDeviceId: r.computerDeviceId, reason: r.reason)
        }
        return PairingResult(ok: false, reason: "unexpected pairing response")
    }

    private func awaitPairingResponse() async -> WireMessage.Payload? {
        await withCheckedContinuation { (c: CheckedContinuation<WireMessage.Payload?, Never>) in
            Task { await self.setPairingContinuation(c) }
        }
    }

    /// Store the continuation for the in-flight pairing response.
    private func setPairingContinuation(_ c: CheckedContinuation<WireMessage.Payload?, Never>) {
        if pairingFailed {
            c.resume(returning: nil)
            return
        }
        pairingContinuation = c
    }

    /// Forward a pairing response to the waiting continuation.
    private func handleEvent(_ event: SignalingEvent) {
        switch event {
        case .message(let msg) where msg.type == .pairingResponse:
            pairingContinuation?.resume(returning: msg.payload)
            pairingContinuation = nil
        case .failed, .closed:
            // The connection died before the response: unblock the waiter
            // instead of letting it hang until the timeout.
            pairingFailed = true
            pairingContinuation?.resume(returning: nil)
            pairingContinuation = nil
        default:
            break
        }
    }
}

