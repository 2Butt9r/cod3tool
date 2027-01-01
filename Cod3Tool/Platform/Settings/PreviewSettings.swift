// PreviewSettings.swift
// 預覽外部資源設定（todo: HTML 預覽, rules.md §7）：預設關閉，HTML/Markdown
// 預覽阻擋外部 http(s) 資源；使用者在設定打開後，外部 CSS、圖片、
// JavaScript、字體、媒體與 iframe 全部允許（2026-12-13 選項 C），但
// WKWebView 沙箱維持（無原生 bridge、non-persistent data store）。
// Pure logic + UserDefaults persistence, no SwiftUI (rules.md §3.4).

import Foundation

enum PreviewSettingsStore {
    private enum Keys {
        static let allowExternalResources = "preview.allowExternalResources"
    }

    /// Whether previews may load external http(s) resources. Default false.
    static func loadAllowExternalResources() -> Bool {
        UserDefaults.standard.bool(forKey: Keys.allowExternalResources)
    }

    static func saveAllowExternalResources(_ allow: Bool) {
        UserDefaults.standard.set(allow, forKey: Keys.allowExternalResources)
    }
}
