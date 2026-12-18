// FileOpenKind.swift
// How a file is opened from the file-tree drawer (rules.md §4.3):
//   - image files (.png/.jpg/.jpeg/.gif/.webp) -> preview directly, no prompt
//   - previewable text (.md/.html)             -> ask editor or preview
//   - everything else (.swift/.txt/.json/...)  -> editor directly
// Pure logic with no SwiftUI (rules.md §3.4); unit-tested in Cod3ToolAppTests.

import Foundation

public enum FileOpenKind: Equatable, Sendable {
    case editor
    case preview
    case ask

    /// Image extensions opened straight into the preview (no prompt).
    public static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp"
    ]
    /// Text extensions that render as a preview, so the user picks the mode.
    public static let previewableExtensions: Set<String> = [
        "md", "html"
    ]

    /// Decide how to open a file given its extension ("" when it has none).
    public static func classify(extension: String) -> FileOpenKind {
        let ext = `extension`.lowercased()
        if imageExtensions.contains(ext) { return .preview }
        if previewableExtensions.contains(ext) { return .ask }
        return .editor
    }
}
