// FileIcons.swift
// SF Symbol + color for a file-tree row, chosen by file extension
// (todo: 檔案樹 UI). Folders always use the folder icon.

import SwiftUI

enum FileIcons {
    static func symbol(for file: RemoteFile) -> String {
        if file.isDirectory { return "folder.fill" }
        switch file.fileExtension.lowercased() {
        case "swift":
            return "chevron.left.forwardslash.chevron.right"
        case "md", "markdown":
            return "doc.richtext"
        case "html", "htm":
            return "globe"
        case "json":
            return "curlybraces"
        case "js", "ts", "jsx", "tsx":
            return "chevron.left.forwardslash.chevron.right"
        case "cs", "c", "cpp", "cc", "h", "hpp":
            return "chevron.left.forwardslash.chevron.right"
        case "go":
            return "chevron.left.forwardslash.chevron.right"
        case "sh", "bash", "ps1", "bat":
            return "terminal"
        case "yml", "yaml":
            return "doc.text"
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "svg":
            return "photo"
        case "txt", "log":
            return "doc.text"
        default:
            return "doc"
        }
    }

    static func color(for file: RemoteFile) -> Color {
        if file.isDirectory { return .blue }
        switch file.fileExtension.lowercased() {
        case "swift":
            return .orange
        case "md", "markdown":
            return .purple
        case "html", "htm":
            return .teal
        case "json", "yml", "yaml":
            return .brown
        case "js", "ts", "jsx", "tsx":
            return .yellow
        case "cs", "c", "cpp", "cc", "h", "hpp":
            return .indigo
        case "go":
            return .cyan
        case "sh", "bash", "ps1", "bat":
            return .gray
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "svg":
            return .green
        default:
            return .secondary
        }
    }
}
