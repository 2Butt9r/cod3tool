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
