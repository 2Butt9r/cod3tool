// PreviewEngineTests.swift
// Unit tests for the preview phase (todo: 單元測試 Markdown → HTML 轉換、
// 危險標籤過濾; Phase 6 預覽器).

import XCTest
@testable import Cod3ToolApp

final class PreviewEngineTests: XCTestCase {

    // MARK: Markdown -> HTML

    func testHeadings() {
        let html = PreviewEngine.markdownToHTML("# Title\n\n## Sub\n\n###### Deep")
        XCTAssertTrue(html.contains("<h1>Title</h1>"), html)
        XCTAssertTrue(html.contains("<h2>Sub</h2>"), html)
        XCTAssertTrue(html.contains("<h6>Deep</h6>"), html)
    }

    func testParagraphInlineFormatting() {
        let html = PreviewEngine.markdownToHTML("Hello **bold** and *italic* and `code` and ~~gone~~")
        XCTAssertTrue(html.contains("<strong>bold</strong>"), html)
        XCTAssertTrue(html.contains("<em>italic</em>"), html)
        XCTAssertTrue(html.contains("<code>code</code>"), html)
        XCTAssertTrue(html.contains("<del>gone</del>"), html)
    }

    func testCodeSpanIsNotInterpreted() {
        let html = PreviewEngine.markdownToHTML("Use `**not bold** <b>` here")
        XCTAssertTrue(html.contains("<code>**not bold** &lt;b&gt;</code>"), html)
        XCTAssertFalse(html.contains("<strong>"), html)
    }

    func testFencedCodeBlockEscapesHTML() {
        let html = PreviewEngine.markdownToHTML("```swift\nlet x = a < b && c > d\n```")
        XCTAssertTrue(html.contains("language-swift"), html)
        XCTAssertTrue(html.contains("a &lt; b &amp;&amp; c &gt; d"), html)
    }

    func testListsAndNesting() {
        let html = PreviewEngine.markdownToHTML("- one\n- two\n  - nested\n\n1. first\n2. second")
        XCTAssertTrue(html.contains("<ul>"), html)
        XCTAssertTrue(html.contains("<li>one</li>"), html)
        XCTAssertTrue(html.contains("<li>nested</li>"), html)
        XCTAssertTrue(html.contains("<ol>"), html)
        XCTAssertTrue(html.contains("<li>first</li>"), html)
    }

    func testTaskListCheckbox() {
        let html = PreviewEngine.markdownToHTML("- [ ] todo\n- [x] done")
        XCTAssertTrue(html.contains("type=\"checkbox\" disabled> todo"), html)
        XCTAssertTrue(html.contains("disabled checked> done"), html)
    }

    func testTable() {
        let md = "| Name | Count |\n| :--- | ---: |\n| apple | 3 |\n| pear | 5 |"
        let html = PreviewEngine.markdownToHTML(md)
        XCTAssertTrue(html.contains("<table>"), html)
        XCTAssertTrue(html.contains("<th style=\"text-align:left\">Name</th>"), html)
        XCTAssertTrue(html.contains("<th style=\"text-align:right\">Count</th>"), html)
        XCTAssertTrue(html.contains("<td style=\"text-align:right\">3</td>"), html)
    }

    func testLinkAndRelativeImage() {
        let html = PreviewEngine.markdownToHTML("[site](https://example.com) ![pic](images/a.png)")
        XCTAssertTrue(html.contains("<a href=\"https://example.com\">site</a>"), html)
        // Relative image paths stay relative; the WebView scheme handler
        // resolves them against the file folder.
        XCTAssertTrue(html.contains("<img src=\"images/a.png\" alt=\"pic\">"), html)
    }

    func testBlockquoteAndRule() {
        let html = PreviewEngine.markdownToHTML("> quoted\n\n---\n\nafter")
        XCTAssertTrue(html.contains("<blockquote>"), html)
        XCTAssertTrue(html.contains("quoted"), html)
        XCTAssertTrue(html.contains("<hr>"), html)
    }

    func testMalformedMarkdownDoesNotCrash() {
        let html = PreviewEngine.markdownToHTML("#\n\n**unclosed\n\n[broken](\n\n| a |\n| - |\n\n```\nnever closed")
        XCTAssertFalse(html.isEmpty)
    }

    // MARK: Dangerous tag filtering

    func testScriptTagRemovedWithContent() {
        let html = PreviewEngine.markdownToHTML("before\n\n<script>alert(1)</script>\n\nafter")
        XCTAssertFalse(html.lowercased().contains("<script"), html)
        XCTAssertFalse(html.contains("alert(1)"), html)
        XCTAssertTrue(html.contains("before"), html)
        XCTAssertTrue(html.contains("after"), html)
    }

    func testIframeAndFormRemoved() {
        let html = PreviewEngine.sanitizeHTML(
            "<p>ok</p><iframe src=\"https://evil.example\"></iframe><form action=\"/x\"><input></form>")
        XCTAssertFalse(html.lowercased().contains("<iframe"), html)
        XCTAssertFalse(html.lowercased().contains("<form"), html)
        XCTAssertFalse(html.lowercased().contains("<input"), html)
        XCTAssertTrue(html.contains("<p>ok</p>"), html)
    }

    func testEventHandlersStripped() {
        let html = PreviewEngine.sanitizeHTML("<img src=\"a.png\" onerror=\"alert(1)\">")
        XCTAssertFalse(html.lowercased().contains("onerror"), html)
        XCTAssertTrue(html.contains("src=\"a.png\""), html)
    }

    func testJavascriptURLsBlocked() {
        let md = PreviewEngine.markdownToHTML("[click](javascript:alert(1))")
        XCTAssertFalse(md.lowercased().contains("javascript:"), md)
        let raw = PreviewEngine.sanitizeHTML("<a href=\"javascript:alert(1)\">x</a>")
        XCTAssertFalse(raw.lowercased().contains("javascript:"), raw)
    }

    func testInlineRawHTMLSanitized() {
        let html = PreviewEngine.markdownToHTML("text <b onclick=\"evil()\">bold</b> end")
        XCTAssertTrue(html.contains("<b>bold</b>"), html)
        XCTAssertFalse(html.lowercased().contains("onclick"), html)
    }

    // MARK: Relative path resolution

    func testResolveRelativePath() {
        XCTAssertEqual(
            PreviewEngine.resolveRelativePath("images/a.png", baseDirectory: "/docs"),
            "/docs/images/a.png")
        XCTAssertEqual(
            PreviewEngine.resolveRelativePath("../shared/style.css", baseDirectory: "/docs/sub"),
            "/docs/shared/style.css")
        XCTAssertEqual(
            PreviewEngine.resolveRelativePath("/root.css", baseDirectory: "/docs"),
            "/root.css")
        XCTAssertEqual(
            PreviewEngine.resolveRelativePath("a.png?v=2#frag", baseDirectory: "/docs"),
            "/docs/a.png")
    }

    func testResolveRelativePathClampsAboveRoot() {
        XCTAssertEqual(
            PreviewEngine.resolveRelativePath("../../etc/passwd", baseDirectory: "/docs"),
            "/etc/passwd")
    }

    func testResolveExternalURLReturnsNil() {
        XCTAssertNil(PreviewEngine.resolveRelativePath("https://example.com/a.png", baseDirectory: "/docs"))
        XCTAssertNil(PreviewEngine.resolveRelativePath("data:image/png;base64,xx", baseDirectory: "/docs"))
        XCTAssertNil(PreviewEngine.resolveRelativePath("", baseDirectory: "/docs"))
    }

    func testDirectoryOfPath() {
        XCTAssertEqual(PreviewEngine.directory(of: "/a/b/c.md"), "/a/b")
        XCTAssertEqual(PreviewEngine.directory(of: "/c.md"), "/")
    }

    // MARK: Document wrapping / kind classification

    func testWrapDocumentCSPWhenExternalBlocked() {
        let blocked = PreviewEngine.wrapDocument(bodyHTML: "<p>x</p>", title: "t", allowExternalResources: false)
        XCTAssertTrue(blocked.contains("Content-Security-Policy"), blocked)
        let allowed = PreviewEngine.wrapDocument(bodyHTML: "<p>x</p>", title: "t", allowExternalResources: true)
        XCTAssertFalse(allowed.contains("Content-Security-Policy"), allowed)
    }

    func testPreviewKindClassification() {
        XCTAssertEqual(PreviewKind.classify(path: "/a/README.md"), .markdown)
        XCTAssertEqual(PreviewKind.classify(path: "/a/index.html"), .html)
        XCTAssertEqual(PreviewKind.classify(path: "/a/photo.JPG"), .image)
        XCTAssertEqual(PreviewKind.classify(path: "/a/pic.webp"), .image)
        XCTAssertEqual(PreviewKind.classify(path: "/a/big.log"), .text)
    }
}
