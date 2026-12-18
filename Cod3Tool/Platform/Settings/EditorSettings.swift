// EditorSettings.swift
// 檔案大小上限設定（todo: 檔案大小上限）：使用者可在設定裡自行填入 KB，
// 預設 1 MB（1024 KB）。超過上限的檔案：先警告、預設唯讀預覽；使用者明確
// 選擇後才進入分段編輯模式（一段預設 256 KB）。
// Pure logic + UserDefaults persistence, no SwiftUI (rules.md §3.4).

import Foundation

/// User-tunable file size limit for the editor, stored in KB.
struct EditorSettings: Equatable {
    /// Maximum file size the editor opens normally, in KB. Default 1 MB = 1024 KB.
    var fileSizeLimitKB: Int

    /// Chunk size for chunked editing of over-limit files, in KB. Default 256 KB.
    var chunkSizeKB: Int

    static let defaultFileSizeLimitKB = 1024
    static let defaultChunkSizeKB = 256

    init(fileSizeLimitKB: Int = EditorSettings.defaultFileSizeLimitKB,
         chunkSizeKB: Int = EditorSettings.defaultChunkSizeKB) {
        self.fileSizeLimitKB = fileSizeLimitKB
        self.chunkSizeKB = chunkSizeKB
    }

    /// The size limit in bytes.
    var fileSizeLimitBytes: Int64 { Int64(fileSizeLimitKB) * 1024 }
    /// The chunk size in bytes.
    var chunkSizeBytes: Int64 { Int64(chunkSizeKB) * 1024 }
}

/// Loads/saves `EditorSettings` in UserDefaults so they survive restarts.
enum EditorSettingsStore {
    private enum Keys {
        static let fileSizeLimitKB = "editor.fileSizeLimitKB"
        static let chunkSizeKB = "editor.chunkSizeKB"
    }

    /// Currently stored editor settings (defaults when unset or non-positive).
    static func load() -> EditorSettings {
        let d = UserDefaults.standard
        let limit = d.integer(forKey: Keys.fileSizeLimitKB)
        let chunk = d.integer(forKey: Keys.chunkSizeKB)
        return EditorSettings(
            fileSizeLimitKB: limit > 0 ? limit : EditorSettings.defaultFileSizeLimitKB,
            chunkSizeKB: chunk > 0 ? chunk : EditorSettings.defaultChunkSizeKB
        )
    }

    /// Persist the given editor settings.
    static func save(_ settings: EditorSettings) {
        let d = UserDefaults.standard
        d.set(settings.fileSizeLimitKB, forKey: Keys.fileSizeLimitKB)
        d.set(settings.chunkSizeKB, forKey: Keys.chunkSizeKB)
    }
}