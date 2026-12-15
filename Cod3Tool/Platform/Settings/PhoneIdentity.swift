// PhoneIdentity.swift
// Provides a stable per-app, per-device identifier used as the phone's
// `deviceId` in signaling / pairing messages.
//
// `identifierForVendor` is stable for the app on a given device and requires
// no permission. It is the right choice for a phone device id until the
// ed25519 device key lands (todo: PairingService 1/2).

import UIKit

enum PhoneIdentity {
    /// A stable device identifier, or a fresh UUID if the vendor id is nil.
    static var deviceId: String {
        UIDevice.current.identifierForVendor?.uuidString ?? UUID().uuidString
    }
}