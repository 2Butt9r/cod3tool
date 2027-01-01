// AppearanceSettings.swift
// 主題設定（Phase 8，rules.md §4.5 外觀）：跟隨系統 / 亮色 / 暗色，全域套用。

import Foundation
import SwiftUI

enum AppTheme: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: return "跟隨系統"
        case .light: return "亮色"
        case .dark: return "暗色"
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

enum AppearanceSettingsStore {
    private static let key = "appearance.theme"
    static func load() -> AppTheme {
        AppTheme(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .system
    }
    static func save(_ theme: AppTheme) {
        UserDefaults.standard.set(theme.rawValue, forKey: key)
    }
}

/// 編輯器字體大小 %（Phase 8）：100% = 14pt，步進 10%，範圍 70%–200%。
enum EditorFontSettings {
    static let baseFontSize: Double = 14
    static let defaultPercent = 100
    static let minPercent = 70
    static let maxPercent = 200
    static let stepPercent = 10
    private static let key = "editor.fontScalePercent"

    static func loadPercent() -> Int { clamp(UserDefaults.standard.integer(forKey: key)) }
    static func savePercent(_ percent: Int) {
        UserDefaults.standard.set(clamp(percent), forKey: key)
    }
    static func increase(_ percent: Int) -> Int { clamp(percent + stepPercent) }
    static func decrease(_ percent: Int) -> Int { clamp(percent - stepPercent) }
    static func fontSize(forPercent percent: Int) -> Double {
        max(1, baseFontSize * Double(clamp(percent)) / 100.0)
    }
    private static func clamp(_ percent: Int) -> Int {
        percent == 0 ? defaultPercent : min(max(percent, minPercent), maxPercent)
    }
}
