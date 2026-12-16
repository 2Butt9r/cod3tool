// KeyboardSettings.swift
// User preferences for the custom keyboard (todo: 鍵盤本體).
//
// 震動回饋預設開啟，可在「設定 ??鍵盤」關閉（rules.md §4.5 鍵盤設定）。

import Foundation
import UIKit

/// Persisted preferences for the custom keyboard.
struct KeyboardSettings {
    /// Whether key presses trigger haptic feedback. Default: on.
    var hapticsEnabled: Bool
}

/// Loads and saves `KeyboardSettings` in UserDefaults so they survive restarts.
enum KeyboardSettingsStore {
    private enum Keys {
        static let hapticsEnabled = "keyboard.hapticsEnabled"
    }

    /// The currently stored keyboard settings (haptics on by default).
    static func load() -> KeyboardSettings {
        let d = UserDefaults.standard
        return KeyboardSettings(
            hapticsEnabled: d.object(forKey: Keys.hapticsEnabled) as? Bool ?? true
        )
    }

    /// Persists the given keyboard settings.
    static func save(_ settings: KeyboardSettings) {
        UserDefaults.standard.set(settings.hapticsEnabled, forKey: Keys.hapticsEnabled)
    }
}

/// Haptic feedback for the custom keyboard.
///
/// No-ops when the user turned haptics off in Settings. The generator is
/// prepared once so the first key press does not add latency.
enum KeyboardHaptics {
    private static let generator = UIImpactFeedbackGenerator(style: .light)

    static func prepare() {
        generator.prepare()
    }

    /// Light tap on key press (mirrors the iOS system keyboard feel).
    static func keyPress() {
        guard KeyboardSettingsStore.load().hapticsEnabled else { return }
        generator.impactOccurred()
    }
}