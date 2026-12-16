// ReconnectSchedule.swift
// Reconnect backoff for dropped connections (todo: 斷線重連).
//
// Delays: 2s → 5s → 10s → 30s, then 30s forever. After ~30s of
// consecutive failures the app should show a concrete hint under
// 「重新連線中」(no popups).

import Foundation

public struct ReconnectSchedule: Sendable {
    /// 2 → 5 → 10 → 30, then capped at `maximum`.
    public static let delays: [TimeInterval] = [2, 5, 10, 30]
    public static let maximum: TimeInterval = 30
    /// Show the concrete hint after this much consecutive failure time.
    public static let hintAfter: TimeInterval = 30

    public init() {}

    /// Delay (seconds) to wait before the given 0-based reconnect attempt.
    public static func delay(forAttempt attempt: Int) -> TimeInterval {
        guard attempt >= 0 else { return maximum }
        if attempt < delays.count { return delays[attempt] }
        return maximum
    }
}
