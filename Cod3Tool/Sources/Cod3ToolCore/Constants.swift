// Constants.swift
// Fixed public endpoints for the Cod3Tool signaling + relay infrastructure.
//
// Per the project rules, the app and the desktop agent hardcode the Taiwan FRP
// public address. We never hardcode the author's home IP. The FRP tunnel is
// registered as:
//   proxy name : cod3tool
//   remote     : chung-cht1.taiwanfrp.me:18443  (Taiwan FRP node, Taichung CHT)
//   local      : 127.0.0.1:18443  (on the author's home machine)
//   KCP low-latency : on
//   real client IP  : on (Proxy Protocol v2)
//
// All signaling, pairing, and relay traffic goes through this single port.
// Devices are distinguished by device ID, not by port.

import Foundation

/// Fixed public endpoints. Do not replace with a home-network IP.
public enum Cod3ToolEndpoint {
    /// WSS base URL for the signaling + relay server, reachable from the
    /// public internet via Taiwan FRP. Both the phone app and the desktop
    /// agent connect here.
    ///
    /// The signaling WebSocket is at `{base}/ws`.
    /// The relay WebSocket is at `{base}/relay?token=<pairingToken>`.
    public static let signalingBaseURL: URL =
        URL(string: "wss://chung-cht1.taiwanfrp.me:18443")!

    /// Convenience: the full signaling WebSocket URL.
    public static var signalingURL: URL {
        signalingBaseURL.appendingPathComponent("ws")
    }

    /// Build the relay WebSocket URL for a given pairing token.
    public static func relayURL(token: String) -> URL {
        var comps = URLComponents(url: signalingBaseURL.appendingPathComponent("relay"),
                                  resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "token", value: token)]
        return comps.url!
    }
}

/// Protocol version exchanged during pairing/connection (DECISIONS.md §18).
///
/// Integer, starts at 1. When the peer's version is outside the supported
/// range the clients refuse to connect and show a plain-Chinese message
/// ("手機端太舊，請更新 App" / "電腦端太舊，請更新電腦端") instead of a
/// generic connection failure.
public enum Cod3ToolProtocol {
    /// This client's protocol version.
    public static let current = 1

    /// Oldest peer protocol version this client can still talk to.
    public static let minimumSupported = 1

    /// True when `peerVersion` is compatible with this client.
    /// `nil` (field missing) means the peer is too old to send a version at
    /// all — incompatible.
    public static func isCompatible(_ peerVersion: Int?) -> Bool {
        guard let peerVersion else { return false }
        return (minimumSupported...current).contains(peerVersion)
    }
}
