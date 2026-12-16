// FileOpenKindTests.swift
// Unit tests for the file-open classification used by the file-tree drawer
// (todo: 檔案樹 UI, rules.md §4.3).

import XCTest
@testable import Cod3ToolApp

final class FileOpenKindTests: XCTestCase {
    func testImageFilesOpenInPreviewWithoutPrompt() {
        for ext in ["png", "jpg", "jpeg", "gif", "webp"] {
            XCTAssertEqual(FileOpenKind.classify(extension: ext), .preview, ext)
        }
    }

    func testPreviewableTextAsksForMode() {
        XCTAssertEqual(FileOpenKind.classify(extension: "md"), .ask)
        XCTAssertEqual(FileOpenKind.classify(extension: "html"), .ask)
        // Extension matching is case-insensitive.
        XCTAssertEqual(FileOpenKind.classify(extension: "MD"), .ask)
        XCTAssertEqual(FileOpenKind.classify(extension: "HTML"), .ask)
    }

    func testEverythingElseOpensInEditor() {
        for ext in ["swift", "txt", "json", "go", "cs", ""] {
            XCTAssertEqual(FileOpenKind.classify(extension: ext), .editor, ext)
        }
    }
}
