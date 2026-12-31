import XCTest
@testable import Cod3ToolCore

/// Tests for the hybrid syntax-highlighting engine (todo: 語法高亮).
final class HighlightEngineTests: XCTestCase {

    // MARK: Language detection

    func testDetectLanguageFromExtension() {
        XCTAssertEqual(HighlightLanguage.detect(path: "a/b/Main.swift"), .swift)
        XCTAssertEqual(HighlightLanguage.detect(path: "README.MD"), .markdown)
        XCTAssertEqual(HighlightLanguage.detect(path: "page.html"), .html)
        XCTAssertEqual(HighlightLanguage.detect(path: "page.htm"), .html)
        XCTAssertEqual(HighlightLanguage.detect(path: "config.json"), .json)
        XCTAssertEqual(HighlightLanguage.detect(path: "notes.txt"), .plain)
        XCTAssertEqual(HighlightLanguage.detect(path: "noext"), .plain)
    }

    // MARK: Hybrid policy (200 KB threshold)

    func testLargeFileThreshold() {
        XCTAssertFalse(HighlightPolicy.isLarge(byteCount: 200 * 1024))
        XCTAssertTrue(HighlightPolicy.isLarge(byteCount: 200 * 1024 + 1))
    }

    // MARK: Tokenizers

    func testSwiftTokenizerFindsKeywordsStringsCommentsNumbers() {
        let src = """
        // a comment
        let name = "hello"
        func f() -> Int { return 42 }
        """
        let spans = RegexHighlighter(language: .swift).tokenize(src)
        let kinds = Set(spans.map { $0.kind })
        XCTAssertTrue(kinds.contains(.comment))
        XCTAssertTrue(kinds.contains(.keyword))
        XCTAssertTrue(kinds.contains(.string))
        XCTAssertTrue(kinds.contains(.number))
        assertSortedNonOverlapping(spans, text: src)
    }

    func testJSONTokenizerDistinguishesKeysFromStrings() {
        let src = #"{"name": "value", "n": 42, "ok": true}"#
        let spans = RegexHighlighter(language: .json).tokenize(src)
        let keys = spans.filter { $0.kind == .key }
        XCTAssertFalse(keys.isEmpty)
        let ns = src as NSString
        XCTAssertEqual(ns.substring(with: keys.first!.range), "\"name\"")
        assertSortedNonOverlapping(spans, text: src)
    }

    func testHTMLTokenizerFindsTagsAndAttributes() {
        let src = #"<a class="link" href='/x'>text</a>"#
        let spans = RegexHighlighter(language: .html).tokenize(src)
        let kinds = Set(spans.map { $0.kind })
        XCTAssertTrue(kinds.contains(.tag))
        XCTAssertTrue(kinds.contains(.attribute))
        assertSortedNonOverlapping(spans, text: src)
    }

    func testMarkdownTokenizerFindsHeadings() {
        let src = "# Title\nsome `code` here\n## Sub"
        let spans = RegexHighlighter(language: .markdown).tokenize(src)
        let headings = spans.filter { $0.kind == .heading }
        XCTAssertEqual(headings.count, 2)
        assertSortedNonOverlapping(spans, text: src)
    }

    func testPlainLanguageProducesNoSpans() {
        let spans = RegexHighlighter(language: .plain).tokenize("let x = 1")
        XCTAssertTrue(spans.isEmpty)
    }

    // MARK: Engine

    func testEngineFullHighlightForSmallFile() {
        let engine = HighlightEngine()
        let src = "let x = 1 // done"
        let spans = engine.spans(for: src, language: .swift)
        XCTAssertFalse(spans.isEmpty)
        assertSortedNonOverlapping(spans, text: src)
    }

    func testVisibleSpansReturnsDocumentCoordinates() {
        let engine = HighlightEngine()
        let src = "line0 let a = 1\nline1 let b = 2\nline2 let c = 3\nline3 let d = 4"
        // Visible lines 1...2 → spans must be offset into the full document.
        let spans = engine.visibleSpans(text: src, language: .swift, firstLine: 1, lastLine: 2, useRemote: false)
        XCTAssertFalse(spans.isEmpty)
        let ns = src as NSString
        for span in spans {
            XCTAssertGreaterThanOrEqual(span.range.location, 0)
            XCTAssertLessThanOrEqual(span.range.location + span.range.length, ns.length)
        }
        // Nothing from line 0 should be highlighted.
        let line0End = (src as NSString).range(of: "\n").location
        for span in spans {
            XCTAssertGreaterThanOrEqual(span.range.location, line0End + 1)
        }
    }

    func testVisibleSpansWithRemoteHighlighter() {
        final class FakeRemote: RemoteHighlighting {
            private(set) var lastSegment: String?
            func highlight(language: HighlightLanguage, segment: String, completion: @escaping @Sendable ([HighlightSpan]) -> Void) {
                lastSegment = segment
                completion([HighlightSpan(range: NSRange(location: 0, length: 3), kind: .keyword)])
            }
        }
        let engine = HighlightEngine()
        let remote = FakeRemote()
        engine.remote = remote
        let src = "aaa\nbbb\nccc"
        let spans = engine.visibleSpans(text: src, language: .swift, firstLine: 1, lastLine: 1)
        XCTAssertEqual(spans.count, 1)
        // Remote span (0...3 within segment) shifted to document coordinates.
        XCTAssertEqual(spans.first?.range.location, 4) // after "aaa\n"
        XCTAssertEqual(remote.lastSegment, "bbb\n")
    }

    // MARK: tree-sitter

    func testTreeSitterHighlighterLoadsForSwift() {
        let ts = TreeSitterHighlighter(language: .swift)
        XCTAssertNotNil(ts, "tree-sitter swift grammar should load")
        let spans = ts?.tokenize("let x = 1") ?? []
        XCTAssertTrue(spans.contains(where: { $0.kind == .keyword }),
                      "expected a .keyword span for 'let'")
    }

    // MARK: lineSlice

    func testLineSliceExtractsRequestedLines() {
        let src = "l0\nl1\nl2\nl3"
        let slice = HighlightEngine.lineSlice(of: src, firstLine: 1, lastLine: 2)
        XCTAssertEqual(slice.text, "l1\nl2\n")
        XCTAssertEqual(slice.location, 3)
        let last = HighlightEngine.lineSlice(of: src, firstLine: 3, lastLine: 3)
        XCTAssertEqual(last.text, "l3")
        XCTAssertEqual(last.location, 9)
        // Out-of-range first line → empty.
        let oob = HighlightEngine.lineSlice(of: src, firstLine: 99, lastLine: 100)
        XCTAssertEqual(oob.text, "")
    }

    // MARK: Helpers

    private func assertSortedNonOverlapping(_ spans: [HighlightSpan], text: String) {
        let ns = text as NSString
        var previousEnd = 0
        for span in spans {
            XCTAssertGreaterThanOrEqual(span.range.location, previousEnd)
            XCTAssertGreaterThanOrEqual(span.range.location, 0)
            XCTAssertLessThanOrEqual(span.range.location + span.range.length, ns.length)
            previousEnd = span.range.location + span.range.length
        }
    }
}

