// PreviewEngine.swift
// Markdown -> HTML conversion for the preview tab (todo: PreviewEngine,
// rules.md §7). Pure Foundation logic, no SwiftUI/WebKit, so it is unit
// tested directly (PreviewEngineTests).
//
// Supported: ATX headings, paragraphs, bold/italic/strikethrough, inline
// code, links, images (relative paths are kept relative; the preview
// WebView resolves them against the file's folder through the
// cod3tool-preview scheme handler), unordered/ordered lists (nested by
// indentation), blockquotes, horizontal rules, fenced code blocks, tables,
// and task list checkboxes.
//
// Safety: raw HTML in the Markdown is passed through `sanitizeHTML`, which
// removes dangerous elements (script/style/iframe/object/embed/form/...),
// event-handler attributes (on*), and javascript:/data:text/html URLs.
// Malformed Markdown never crashes: anything unrecognized is emitted as
// escaped paragraph text.

import Foundation

enum PreviewEngine {

    // MARK: - Public API

    /// Convert Markdown source to an HTML body fragment.
    static func markdownToHTML(_ markdown: String) -> String {
        let lines = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        var html: [String] = []
        var i = 0
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty { i += 1; continue }

            // Fenced code block.
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let fence = String(trimmed.prefix(3))
                let lang = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces)
                var code: [String] = []
                i += 1
                while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                    code.append(lines[i])
                    i += 1
                }
                i += 1 // closing fence (or EOF)
                let cls = lang.isEmpty ? "" : " class=\"language-\(escapeAttribute(lang))\""
                html.append("<pre><code\(cls)>\(escapeHTML(code.joined(separator: "\n")))\n</code></pre>")
                continue
            }

            // ATX heading.
            if let heading = parseHeading(trimmed) {
                html.append("<h\(heading.level)>\(inline(heading.text))</h\(heading.level)>")
                i += 1
                continue
            }

            // Horizontal rule.
            if isHorizontalRule(trimmed) {
                html.append("<hr>")
                i += 1
                continue
            }

            // Table: header row + separator row of dashes.
            if trimmed.contains("|"), i + 1 < lines.count,
               isTableSeparator(lines[i + 1]) {
                let header = splitTableRow(trimmed)
                let aligns = splitTableRow(lines[i + 1].trimmingCharacters(in: .whitespaces))
                    .map { cell -> String in
                        let c = cell.trimmingCharacters(in: .whitespaces)
                        if c.hasPrefix(":") && c.hasSuffix(":") { return "center" }
                        if c.hasSuffix(":") { return "right" }
                        return "left"
                    }
                i += 2
                var rows: [[String]] = []
                while i < lines.count {
                    let rowLine = lines[i].trimmingCharacters(in: .whitespaces)
                    if rowLine.isEmpty || !rowLine.contains("|") { break }
                    rows.append(splitTableRow(rowLine))
                    i += 1
                }
                var table = "<table><thead><tr>"
                for (idx, cell) in header.enumerated() {
                    let align = idx < aligns.count ? aligns[idx] : "left"
                    table += "<th style=\"text-align:\(align)\">\(inline(cell))</th>"
                }
                table += "</tr></thead><tbody>"
                for row in rows {
                    table += "<tr>"
                    for idx in 0..<header.count {
                        let align = idx < aligns.count ? aligns[idx] : "left"
                        let cell = idx < row.count ? row[idx] : ""
                        table += "<td style=\"text-align:\(align)\">\(inline(cell))</td>"
                    }
                    table += "</tr>"
                }
                table += "</tbody></table>"
                html.append(table)
                continue
            }

            // Blockquote: consecutive > lines, rendered recursively.
            if trimmed.hasPrefix(">") {
                var quote: [String] = []
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    guard t.hasPrefix(">") else { break }
                    var content = String(t.dropFirst())
                    if content.hasPrefix(" ") { content = String(content.dropFirst()) }
                    quote.append(content)
                    i += 1
                }
                html.append("<blockquote>\(markdownToHTML(quote.joined(separator: "\n")))</blockquote>")
                continue
            }

            // List (unordered / ordered, nested by indentation).
            if listItem(line) != nil {
                var items: [(indent: Int, ordered: Bool, text: String)] = []
                while i < lines.count, let item = listItem(lines[i]) {
                    items.append(item)
                    i += 1
                }
                html.append(renderList(items, from: 0, baseIndent: items[0].indent).html)
                continue
            }

            // Raw HTML block: pass through the sanitizer.
            if trimmed.hasPrefix("<") {
                var block: [String] = []
                while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                    block.append(lines[i])
                    i += 1
                }
                html.append(sanitizeHTML(block.joined(separator: "\n")))
                continue
            }

            // Paragraph: consecutive plain lines. A following ===/--- line
            // makes it a setext heading.
            var para: [String] = [trimmed]
            i += 1
            var setextLevel: Int? = nil
            while i < lines.count {
                let t = lines[i].trimmingCharacters(in: .whitespaces)
                if t.isEmpty { break }
                if para.count == 1, t.allSatisfy({ $0 == "=" }), !t.isEmpty {
                    setextLevel = 1; i += 1; break
                }
                if para.count == 1, t.allSatisfy({ $0 == "-" }), t.count >= 2 {
                    setextLevel = 2; i += 1; break
                }
                if parseHeading(t) != nil || listItem(lines[i]) != nil
                    || t.hasPrefix(">") || t.hasPrefix("```") || isHorizontalRule(t) {
                    break
                }
                para.append(t)
                i += 1
            }
            if let level = setextLevel {
                html.append("<h\(level)>\(inline(para[0]))</h\(level)>")
            } else {
                html.append("<p>\(inline(para.joined(separator: "\n")))</p>")
            }
        }
        return html.joined(separator: "\n")
    }

    /// Wrap an HTML body fragment in a full document with readable styling.
    /// When external resources are blocked, a CSP meta tag also stops the
    /// page from reaching the network (defense in depth next to the
    /// WebView content rule list).
    static func wrapDocument(bodyHTML: String, title: String, allowExternalResources: Bool) -> String {
        let csp = allowExternalResources
            ? ""
            : "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; img-src cod3tool-preview: data:; style-src 'unsafe-inline' cod3tool-preview:; font-src cod3tool-preview: data:; media-src cod3tool-preview: data:\">"
        return """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        \(csp)
        <title>\(escapeHTML(title))</title>
        <style>
        :root { color-scheme: light dark; }
        body { font-family: -apple-system, sans-serif; font-size: 16px; line-height: 1.55;
               margin: 16px; word-wrap: break-word; }
        pre { background: rgba(127,127,127,0.15); padding: 12px; border-radius: 8px;
              overflow-x: auto; }
        code { font-family: ui-monospace, Menlo, monospace; font-size: 0.9em; }
        p code, li code, td code { background: rgba(127,127,127,0.15);
              padding: 1px 5px; border-radius: 4px; }
        table { border-collapse: collapse; display: block; overflow-x: auto; }
        th, td { border: 1px solid rgba(127,127,127,0.4); padding: 6px 10px; }
        blockquote { border-left: 4px solid rgba(127,127,127,0.4); margin-left: 0;
              padding-left: 12px; color: rgba(127,127,127,0.95); }
        img { max-width: 100%; height: auto; }
        a { color: #0a84ff; }
        </style></head><body>
        \(bodyHTML)
        </body></html>
        """
    }

    /// Resolve a possibly-relative resource path against the previewed
    /// file's directory, returning an absolute SFTP path ("/..." inside the
    /// workspace jail). Returns nil for absolute http(s)/data URLs and for
    /// paths that would escape above the jail root (clamped to root).
    static func resolveRelativePath(_ resource: String, baseDirectory: String) -> String? {
        let trimmed = resource.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return nil }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://")
            || lower.hasPrefix("data:") || lower.hasPrefix("//") {
            return nil
        }
        // Strip query/fragment for the file lookup.
        var path = trimmed
        if let cut = path.firstIndex(where: { $0 == "?" || $0 == "#" }) {
            path = String(path[..<cut])
        }
        path = path.removingPercentEncoding ?? path
        let combined: String
        if path.hasPrefix("/") {
            combined = path
        } else {
            let base = baseDirectory.hasSuffix("/") ? String(baseDirectory.dropLast()) : baseDirectory
            combined = base + "/" + path
        }
        var parts: [String] = []
        for component in combined.split(separator: "/", omittingEmptySubsequences: true) {
            if component == "." { continue }
            if component == ".." {
                if !parts.isEmpty { parts.removeLast() }
                continue
            }
            parts.append(String(component))
        }
        return "/" + parts.joined(separator: "/")
    }

    /// Directory part of an SFTP path ("/a/b/c.md" -> "/a/b", "/c.md" -> "/").
    static func directory(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/"), slash != path.startIndex else { return "/" }
        return String(path[..<slash])
    }

    // MARK: - Sanitizer

    /// Remove dangerous elements/attributes from raw HTML. Script-like
    /// elements are removed with their content; other dangerous tags are
    /// removed keeping text; on* attributes and javascript: URLs are
    /// stripped from remaining tags.
    static func sanitizeHTML(_ html: String) -> String {
        var result = html
        // Elements removed together with their content.
        for tag in ["script", "style", "iframe", "object", "noscript", "template", "title"] {
            result = removeElement(result, tag: tag, withContent: true)
        }
        // Void / structural dangerous tags removed alone.
        for tag in ["embed", "link", "meta", "base", "form", "input", "button",
                    "select", "textarea", "frame", "frameset", "applet"] {
            result = removeElement(result, tag: tag, withContent: false)
        }
        result = stripDangerousAttributes(result)
        return result
    }

    private static func removeElement(_ html: String, tag: String, withContent: Bool) -> String {
        var result = html
        if withContent {
            // <tag ...> ... </tag> (case-insensitive, dot matches newline).
            let pattern = "<\(tag)\\b[^>]*>.*?</\(tag)\\s*>"
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) {
                result = regex.stringByReplacingMatches(
                    in: result, range: NSRange(result.startIndex..., in: result), withTemplate: "")
            }
        }
        // Any remaining open/close/self-closing tag of this name.
        let tagPattern = "</?\(tag)\\b[^>]*/?>"
        if let regex = try? NSRegularExpression(pattern: tagPattern, options: [.caseInsensitive]) {
            result = regex.stringByReplacingMatches(
                in: result, range: NSRange(result.startIndex..., in: result), withTemplate: "")
        }
        return result
    }

    private static func stripDangerousAttributes(_ html: String) -> String {
        var result = html
        // on* event handlers: onClick="..." / onload='...' / onerror=alert(1)
        let handlerPattern = "\\son\\w+\\s*=\\s*(\"[^\"]*\"|'[^']*'|[^\\s>]+)"
        if let regex = try? NSRegularExpression(pattern: handlerPattern, options: [.caseInsensitive]) {
            result = regex.stringByReplacingMatches(
                in: result, range: NSRange(result.startIndex..., in: result), withTemplate: "")
        }
        // javascript: / vbscript: / data:text/html URLs in href/src/action.
        let urlPattern = "(href|src|action|xlink:href)\\s*=\\s*(\"\\s*(?:javascript|vbscript|data\\s*:\\s*text/html)[^\"]*\"|'\\s*(?:javascript|vbscript|data\\s*:\\s*text/html)[^']*')"
        if let regex = try? NSRegularExpression(pattern: urlPattern, options: [.caseInsensitive]) {
            result = regex.stringByReplacingMatches(
                in: result, range: NSRange(result.startIndex..., in: result), withTemplate: "$1=\"#\"")
        }
        return result
    }

    // MARK: - Block helpers

    private static func parseHeading(_ trimmed: String) -> (level: Int, text: String)? {
        var level = 0
        for ch in trimmed {
            if ch == "#" { level += 1 } else { break }
        }
        guard level >= 1, level <= 6 else { return nil }
        let rest = trimmed.dropFirst(level)
        guard rest.hasPrefix(" ") || rest.isEmpty else { return nil }
        var text = rest.trimmingCharacters(in: .whitespaces)
        // Optional closing hashes.
        while text.hasSuffix("#") { text = String(text.dropLast()) }
        return (level, text.trimmingCharacters(in: .whitespaces))
    }

    private static func isHorizontalRule(_ trimmed: String) -> Bool {
        let compact = trimmed.filter { $0 != " " }
        guard compact.count >= 3 else { return false }
        return compact.allSatisfy { $0 == "-" }
            || compact.allSatisfy { $0 == "*" }
            || compact.allSatisfy { $0 == "_" }
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.contains("-") else { return false }
        return t.allSatisfy { $0 == "|" || $0 == "-" || $0 == ":" || $0 == " " }
    }

    private static func splitTableRow(_ row: String) -> [String] {
        var r = row.trimmingCharacters(in: .whitespaces)
        if r.hasPrefix("|") { r = String(r.dropFirst()) }
        if r.hasSuffix("|") { r = String(r.dropLast()) }
        return r.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func listItem(_ line: String) -> (indent: Int, ordered: Bool, text: String)? {
        var indent = 0
        var rest = Substring(line)
        while rest.hasPrefix(" ") { indent += 1; rest = rest.dropFirst() }
        while rest.hasPrefix("\t") { indent += 4; rest = rest.dropFirst() }
        if rest.hasPrefix("- ") || rest.hasPrefix("* ") || rest.hasPrefix("+ ") {
            return (indent, false, String(rest.dropFirst(2)))
        }
        // Ordered: digits then . or )
        var digits = 0
        for ch in rest {
            if ch.isNumber { digits += 1 } else { break }
        }
        if digits > 0 {
            let after = rest.dropFirst(digits)
            if after.hasPrefix(". ") || after.hasPrefix(") ") {
                return (indent, true, String(after.dropFirst(2)))
            }
        }
        return nil
    }

    private static func renderList(
        _ items: [(indent: Int, ordered: Bool, text: String)],
        from start: Int,
        baseIndent: Int
    ) -> (html: String, next: Int) {
        let ordered = items[start].ordered
        var html = ordered ? "<ol>" : "<ul>"
        var i = start
        while i < items.count {
            let item = items[i]
            if item.indent < baseIndent { break }
            if item.indent > baseIndent {
                // Nested list belongs to the previous item; handled below,
                // so this only happens for a malformed first item.
                break
            }
            var text = item.text
            var checkbox = ""
            if text.hasPrefix("[ ] ") {
                checkbox = "<input type=\"checkbox\" disabled> "
                text = String(text.dropFirst(4))
            } else if text.hasPrefix("[x] ") || text.hasPrefix("[X] ") {
                checkbox = "<input type=\"checkbox\" disabled checked> "
                text = String(text.dropFirst(4))
            }
            html += "<li>\(checkbox)\(inline(text))"
            i += 1
            // Nested items (deeper indent) render inside this <li>.
            while i < items.count && items[i].indent > baseIndent {
                let nested = renderList(items, from: i, baseIndent: items[i].indent)
                html += nested.html
                i = nested.next
            }
            html += "</li>"
        }
        html += ordered ? "</ol>" : "</ul>"
        return (html, i)
    }

    // MARK: - Inline rendering

    /// Render inline Markdown: code spans first (protected), then images,
    /// links, bold/italic/strikethrough. Raw inline HTML is sanitized;
    /// everything else is escaped.
    static func inline(_ text: String) -> String {
        // Split out code spans so their content is never interpreted.
        var segments: [(isCode: Bool, text: String)] = []
        var current = ""
        var idx = text.startIndex
        while idx < text.endIndex {
            if text[idx] == "`" {
                // Count the backtick run.
                var runEnd = idx
                while runEnd < text.endIndex && text[runEnd] == "`" {
                    runEnd = text.index(after: runEnd)
                }
                let ticks = text.distance(from: idx, to: runEnd)
                let fence = String(repeating: "`", count: ticks)
                if let close = text.range(of: fence, range: runEnd..<text.endIndex) {
                    if !current.isEmpty { segments.append((false, current)); current = "" }
                    segments.append((true, String(text[runEnd..<close.lowerBound])))
                    idx = close.upperBound
                    continue
                }
            }
            current.append(text[idx])
            idx = text.index(after: idx)
        }
        if !current.isEmpty { segments.append((false, current)) }

        return segments.map { segment in
            segment.isCode
                ? "<code>\(escapeHTML(segment.text))</code>"
                : inlineNonCode(segment.text)
        }.joined()
    }

    private static func inlineNonCode(_ text: String) -> String {
        var result = ""
        var rest = Substring(text)
        while !rest.isEmpty {
            // Image ![alt](src "title")
            if rest.hasPrefix("!["), let parsed = parseLink(rest.dropFirst()) {
                let src = safeURL(parsed.url)
                result += "<img src=\"\(escapeAttribute(src))\" alt=\"\(escapeAttribute(parsed.label))\">"
                rest = parsed.remainder
                continue
            }
            // Link [label](url)
            if rest.hasPrefix("["), let parsed = parseLink(rest) {
                let href = safeURL(parsed.url)
                result += "<a href=\"\(escapeAttribute(href))\">\(inlineNonCode(parsed.label))</a>"
                rest = parsed.remainder
                continue
            }
            // Bold **text** / __text__
            if rest.hasPrefix("**") || rest.hasPrefix("__") {
                let marker = String(rest.prefix(2))
                if let close = rest.dropFirst(2).range(of: marker) {
                    let inner = rest.dropFirst(2)[..<close.lowerBound]
                    result += "<strong>\(inlineNonCode(String(inner)))</strong>"
                    rest = rest[close.upperBound...]
                    continue
                }
            }
            // Strikethrough ~~text~~
            if rest.hasPrefix("~~"), let close = rest.dropFirst(2).range(of: "~~") {
                let inner = rest.dropFirst(2)[..<close.lowerBound]
                result += "<del>\(inlineNonCode(String(inner)))</del>"
                rest = rest[close.upperBound...]
                continue
            }
            // Italic *text* / _text_
            if rest.hasPrefix("*") || rest.hasPrefix("_") {
                let marker = rest.first!
                let after = rest.dropFirst()
                if let close = after.firstIndex(of: marker), close != after.startIndex {
                    let inner = after[..<close]
                    result += "<em>\(inlineNonCode(String(inner)))</em>"
                    rest = after[after.index(after: close)...]
                    continue
                }
            }
            // Autolink <https://...> (before raw-tag handling).
            if rest.hasPrefix("<http"), let gt = rest.firstIndex(of: ">") {
                let url = String(rest.dropFirst()[..<gt])
                result += "<a href=\"\(escapeAttribute(safeURL(url)))\">\(escapeHTML(url))</a>"
                rest = rest[rest.index(after: gt)...]
                continue
            }
            // Raw inline HTML tag: sanitize and pass through.
            if rest.hasPrefix("<"),
               let gt = rest.firstIndex(of: ">") {
                let tag = String(rest[...gt])
                if tag.range(of: "^</?[A-Za-z][^>]*>$", options: .regularExpression) != nil {
                    result += sanitizeHTML(tag)
                    rest = rest[rest.index(after: gt)...]
                    continue
                }
            }
            let ch = rest.first!
            result += escapeHTML(String(ch))
            rest = rest.dropFirst()
        }
        return result
    }

    /// Parse [label](url) at the start of `text`.
    private static func parseLink(_ text: Substring) -> (label: String, url: String, remainder: Substring)? {
        guard text.hasPrefix("["),
              let closeBracket = text.firstIndex(of: "]") else { return nil }
        let label = String(text[text.index(after: text.startIndex)..<closeBracket])
        let afterBracket = text.index(after: closeBracket)
        guard afterBracket < text.endIndex, text[afterBracket] == "(",
              let closeParen = text[afterBracket...].firstIndex(of: ")") else { return nil }
        var url = String(text[text.index(after: afterBracket)..<closeParen])
            .trimmingCharacters(in: .whitespaces)
        // Optional title: url "title" / url 'title'
        if let space = url.firstIndex(of: " ") {
            url = String(url[..<space])
        }
        if url.hasPrefix("<") && url.hasSuffix(">") {
            url = String(url.dropFirst().dropLast())
        }
        return (label, url, text[text.index(after: closeParen)...])
    }

    /// Block javascript:/vbscript:/data:text/html URLs from Markdown links.
    private static func safeURL(_ url: String) -> String {
        let lower = url.trimmingCharacters(in: .whitespaces).lowercased()
        if lower.hasPrefix("javascript:") || lower.hasPrefix("vbscript:")
            || lower.hasPrefix("data:text/html") {
            return "#"
        }
        return url
    }

    // MARK: - Escaping

    static func escapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    static func escapeAttribute(_ text: String) -> String {
        escapeHTML(text).replacingOccurrences(of: "\"", with: "&quot;")
    }
}
