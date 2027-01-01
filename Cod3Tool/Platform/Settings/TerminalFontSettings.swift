// TerminalFontSettings.swift
// 字體大小（todo: 字體大小）：Terminal 字體大小在設定裡用 % 顯示、
// 用加減的方式調整。100% = 基礎字級（Menlo 14pt）。
// Pure logic + UserDefaults persistence, no SwiftUI (rules.md §3.4).

import Foundation

/// User-tunable terminal font scale, stored as a percentage (100 = base size).
enum TerminalFontSettings {
    /// Base point size at 100% (matches the original hardcoded Menlo 14).
    static let baseFontSize: Double = 14
    static let defaultPercent = 100
    static let minPercent = 70
    static let maxPercent = 200
    static let stepPercent = 10

    private enum Keys {
        static let fontScalePercent = "terminal.fontScalePercent"
    }

    /// Currently stored scale percent, clamped to the allowed range.
    /// Defaults to 100% when unset or out of range.
    static func loadPercent() -> Int {
        let stored = UserDefaults.standard.integer(forKey: Keys.fontScalePercent)
        return stored == 0 ? defaultPercent : clamp(stored)
    }

    /// Persist the given scale percent (clamped).
    static func savePercent(_ percent: Int) {
        UserDefaults.standard.set(clamp(percent), forKey: Keys.fontScalePercent)
    }

    /// One step up (+step), clamped.
    static func increase(_ percent: Int) -> Int {
        clamp(percent + stepPercent)
    }

    /// One step down (-step), clamped.
    static func decrease(_ percent: Int) -> Int {
        clamp(percent - stepPercent)
    }

    /// Convert a percent scale into an actual point size (>= 1pt).
    static func fontSize(forPercent percent: Int) -> Double {
        max(1, baseFontSize * Double(clamp(percent)) / 100.0)
    }

    private static func clamp(_ percent: Int) -> Int {
        min(max(percent, minPercent), maxPercent)
    }
}