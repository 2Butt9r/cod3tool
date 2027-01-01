// CertPinStore.swift
// Stores the signaling server certificate fingerprint learned from the
// pairing QR code (DECISIONS.md section 19). One pin for the one fixed
// signaling endpoint; re-pairing (new QR) replaces it, which is also how
// certificate rotation is handled.

import Foundation
import Cod3ToolCore

struct CertPinStore {
    private let defaults: UserDefaults
    private let key = "cod3tool.certPin"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The pinned fingerprint (normalized base64url), if a QR code with
    /// fp= has been scanned.
    var pin: String? {
        guard let raw = defaults.string(forKey: key) else { return nil }
        return CertificatePinning.normalize(raw)
    }

    /// Save a fingerprint from a scanned QR code. Malformed values are
    /// ignored so a bad QR cannot weaken or break the stored pin.
    func save(_ fingerprint: String) {
        guard let normalized = CertificatePinning.normalize(fingerprint) else { return }
        defaults.set(normalized, forKey: key)
    }
}
