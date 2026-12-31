// HighlightEngine.swift
// Syntax highlighting core (todo: 語法高亮). Hybrid policy per docs/todo.md:
//   - Small files (<= 200 KB): the phone highlights the whole file locally.
//     While typing, re-highlight is debounced (see HighlightCoordinator in
//     Features/Editor) so every keystroke never waits for the PC.
//   - Large files (> 200 KB): only the visible range is highlighted. When the
//     user scrolls to a new segment, that segment's colors are computed first
//     (locally via the regex tokenizer, or remotely via RemoteHighlighting
//     over the SSH exec channel) and sent to the phone; scrolled-away
//     segments are unloaded back to plain text and recomputed on scroll back.
//
// Tokenizer strategy: `SyntaxTokenizer` protocol with a shipped regex-based
// tokenizer (RegexHighlighter) covering .swift / .md / .html / .json / .txt.
// tree-sitter (option A, decided) plugs in behind the same protocol once the
// SPM package + grammars are vendored; the engine and policy are unchanged.

import Foundation

// MARK: - Language detection

/// Supported highlight languages (todo scope: .swift / .md / .html / .json / .txt).
public enum HighlightLanguage: String, CaseIterable, Sendable {
    case swift
    case markdown
    case html
    case json
    case plain

    /// Detect from a file path (extension, case-insensitive).
    public static func detect(path: String) -> HighlightLanguage {
        let ext = (path as NSString).pathExtension.lowercased()
        switch ext {
        case "swift": return .swift
        case "md", "markdown": return .markdown
        case "html", "htm": return .html
        case "json": return .json
        default: return .plain
        }
    }
}

// MARK: - Token kinds and spans

/// Semantic token kinds used by highlighters. The app maps these to colors.
public enum HighlightTokenKind: String, CaseIterable, Sendable {
    case keyword
    case string
    case comment
    case number
    case tag
    case attribute
    case heading
    case key
}

/// One highlighted range in the source text. `range` uses UTF-16 offsets
/// (NSRange), matching UITextView/NSAttributedString.
public struct HighlightSpan: Sendable, Equatable {
    public var range: NSRange
    public var kind: HighlightTokenKind

    public init(range: NSRange, kind: HighlightTokenKind) {
        self.range = range
        self.kind = kind
    }
}

// MARK: - Tokenizer protocol (tree-sitter plugs in here)

/// A tokenizer turns source text into semantic spans. Implementations:
/// `RegexHighlighter` (shipped default) and, later, a tree-sitter-backed one.
public protocol SyntaxTokenizer: Sendable {
    var language: HighlightLanguage { get }
    /// Returns non-overlapping spans sorted by location.
    func tokenize(_ text: String) -> [HighlightSpan]
}

// MARK: - Regex tokenizer (shipped default; tree-sitter replaces/augments later)

/// Lightweight regex tokenizer for the five target languages. Good enough for
/// local highlighting of small files and for PC-side segment highlighting of
/// large files; deterministic and dependency-free so it builds/tests in CI.
public struct RegexHighlighter: SyntaxTokenizer {
    public let language: HighlightLanguage
    private let rules: [(regex: NSRegularExpression, kind: HighlightTokenKind)]

    public init(language: HighlightLanguage) {
        self.language = language
        self.rules = Self.rules(for: language)
    }

    public func tokenize(_ text: String) -> [HighlightSpan] {
        let ns = text as NSString
        var spans: [HighlightSpan] = []
        spans.reserveCapacity(rules.count * 8)
        // Rules are ordered by priority: earlier rules win overlapping ranges.
        for rule in rules {
            rule.regex.enumerateMatches(in: text, options: [], range: NSRange(location: 0, length: ns.length)) { match, _, _ in
                guard let match else { return }
                spans.append(HighlightSpan(range: match.range, kind: rule.kind))
            }
        }
        return Self.deduplicate(spans)
    }

    /// Drop overlapping/lower-priority spans, keep source order.
    static func deduplicate(_ spans: [HighlightSpan]) -> [HighlightSpan] {
        let sorted = spans.sorted { a, b in
            if a.range.location != b.range.location { return a.range.location < b.range.location }
            // Same start: longer range first (e.g. a whole tag beats an attribute).
            return a.range.length > b.range.length
        }
        var result: [HighlightSpan] = []
        var end = 0
        for span in sorted {
            if span.range.location >= end {
                result.append(span)
                end = span.range.location + span.range.length
            }
        }
        return result
    }

    static func rules(for language: HighlightLanguage) -> [(NSRegularExpression, HighlightTokenKind)] {
        switch language {
        case .swift:
            return [
                rx(#"/\*[\s\S]*?\*/|//[^\n]*"#, .comment),
                rx(#""(?:\\.|[^"\\])*""#, .string),
                rx(#"\b(?:func|let|var|class|struct|enum|protocol|extension|import|if|else|guard|for|while|return|self|true|false|nil|public|private|internal|fileprivate|open|static|final|override|init|deinit|throw|throws|try|catch|do|switch|case|default|break|continue|where|as|is|some|any|typealias|associatedtype|lazy|weak|unowned|inout|async|await|actor|mutate|get|set|willSet|didSet|super)\b"#, .keyword),
                rx(#"\b\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][+-]?\d+)?\b"#, .number),
            ]
        case .markdown:
            return [
                rx(#"(?m)^#{1,6}[^\n]*"#, .heading),
                rx(#"```[\s\S]*?```|`[^`\n]+`"#, .string),
                rx(#"!\[[^\]]*\]\([^)]*\)|\[[^\]]+\]\([^)]*\)"#, .string),
            ]
        case .html:
            return [
                rx(#"<!--[\s\S]*?-->"#, .comment),
                rx(#"</?[a-zA-Z][a-zA-Z0-9-]*|/?>"#, .tag),
                rx(#"[a-zA-Z-][a-zA-Z0-9-]*(?==)"#, .attribute),
                rx(#""[^"]*"|'[^']*'"#, .string),
            ]
        case .json:
            return [
                rx(#""(?:\\.|[^"\\])*"(?=\s*:(?!//))"#, .key),
                rx(#""(?:\\.|[^"\\])*""#, .string),
                rx(#"\b(?:true|false|null)\b"#, .keyword),
                rx(#"-?\b\d[\d_]*(?:\.\d+)?(?:[eE][+-]?\d+)?\b"#, .number),
            ]
        case .plain:
            return []
        }
    }

    static func rx(_ pattern: String, _ kind: HighlightTokenKind) -> (NSRegularExpression, HighlightTokenKind) {
        let regex = try! NSRegularExpression(pattern: pattern, options: [])
        return (regex, kind)
    }
}

// MARK: - Remote highlighting (PC side over SSH exec channel)

/// Computes highlight spans for a text segment on the PC. The app wires this
/// to the SSH exec channel (Cod3ToolAgent runs the same tokenization and
/// returns spans); used only for large files (> 200 KB) so the phone never
/// waits on the network for small files or while typing.
public protocol RemoteHighlighting: Sendable {
    /// Highlight `segment` (a slice of the full document). Returned ranges are
    /// relative to `segment` (location 0 = first character of the segment).
    func highlight(language: HighlightLanguage,
                   segment: String,
                   completion: @escaping @Sendable ([HighlightSpan]) -> Void)
}

// MARK: - Hybrid policy

/// Decides local-full vs remote/visible-range highlighting by file size.
public enum HighlightPolicy {
    /// Files larger than this (200 KB) are treated as "large": only the visible
    /// range is highlighted, off-screen ranges are unloaded to plain text.
    public static let largeFileThresholdBytes = 200 * 1024

    public static func isLarge(byteCount: Int) -> Bool { byteCount > largeFileThresholdBytes }
}



// MARK: - Engine

/// The highlight engine: applies the hybrid policy and produces spans for a
/// document. Pure and testable; UI wiring lives in Features/Editor.
public final class HighlightEngine: @unchecked Sendable {
    private let tokenizers: [HighlightLanguage: SyntaxTokenizer]
    private let lock = NSLock()

    /// Optional remote highlighter for large files (wired to SSH exec channel).
    public var remote: RemoteHighlighting?

    public init(tokenizers: [HighlightLanguage: SyntaxTokenizer] = [:]) {
        var defaults = tokenizers
        for language in [HighlightLanguage.swift, .markdown, .html, .json] {
            if defaults[language] == nil {
                // tree-sitter first (option A); regex fallback for languages
                // without a vendored grammar (markdown) or if the query fails
                // to load.
                defaults[language] = TreeSitterHighlighter(language: language)
                    ?? RegexHighlighter(language: language)
            }
        }
        self.tokenizers = defaults
    }

    /// Small files: highlight the whole document locally (phone-side).
    public func spans(for text: String, language: HighlightLanguage) -> [HighlightSpan] {
        guard language != .plain else { return [] }
        return tokenizers[language]?.tokenize(text) ?? []
    }

    /// Large files: highlight only the visible line range. Returns spans in
    /// *document* coordinates. If a remote highlighter is configured, the
    /// segment is sent to the PC; otherwise the local tokenizer handles it.
    /// Scrolled-away segments are simply not included — the caller drops them
    /// (unload to plain text) and recomputes when scrolled back.
    ///
    /// - Parameters:
    ///   - text: full document text.
    ///   - language: detected language.
    ///   - firstLine / lastLine: inclusive visible line range (0-based).
    ///   - useRemote: whether to route through `remote` when available.
    public func visibleSpans(text: String,
                             language: HighlightLanguage,
                             firstLine: Int,
                             lastLine: Int,
                             useRemote: Bool = true) -> [HighlightSpan] {
        guard language != .plain else { return [] }
        let segment = HighlightEngine.lineSlice(of: text, firstLine: max(0, firstLine), lastLine: max(0, lastLine))
        guard !segment.text.isEmpty else { return [] }
        let base = segment.location

        if useRemote, let remote {
            var result: [HighlightSpan] = []
            let semaphore = DispatchSemaphore(value: 0)
            remote.highlight(language: language, segment: segment.text) { spans in
                result = spans.map { HighlightSpan(range: NSRange(location: $0.range.location + base, length: $0.range.length), kind: $0.kind) }
                semaphore.signal()
            }
            _ = semaphore.wait(timeout: .now() + 10)
            return lock.withLock { result }
        }
        let local = tokenizers[language]?.tokenize(segment.text) ?? []
        return local.map { HighlightSpan(range: NSRange(location: $0.range.location + base, length: $0.range.length), kind: $0.kind) }
    }

    /// Extract lines [firstLine, lastLine] from the document, returning the
    /// slice text and its location (UTF-16 offset) in the full document.
    public static func lineSlice(of text: String,
                                 firstLine: Int,
                                 lastLine: Int) -> (text: String, location: Int) {
        let s = text as NSString
        guard s.length > 0 else { return ("", 0) }
        var lineStart = 0
        var line = 0
        // Walk to the start of firstLine.
        while line < firstLine {
            let next = s.index(of: "\n", from: lineStart)
            if next == NSNotFound { return ("", 0) }
            lineStart = next + 1
            line += 1
        }
        let base = lineStart
        // Walk past the end of lastLine (include its trailing newline if any).
        var end = lineStart
        var consumed = 0
        while consumed <= lastLine - firstLine {
            let next = s.index(of: "\n", from: end)
            if next == NSNotFound { end = s.length; break }
            end = next + 1
            consumed += 1
        }
        guard end > base else { return ("", base) }
        return (s.substring(with: NSRange(location: base, length: end - base)), base)
    }
}

private extension NSLock {
    @inline(__always) func withLock<T>(_ body: () -> T) -> T {
        lock()
        defer { unlock() }
        return body()
    }
}

private extension NSString {
    /// NSString.index(of:from:) is not available on all platforms (Linux corelibs);
    /// provide a portable equivalent so SPM/CI builds compile everywhere.
    func index(of search: String, from start: Int) -> Int {
        let range = self.range(of: search, options: [], range: NSRange(location: start, length: length - start))
        return range.location == NSNotFound ? NSNotFound : range.location
    }
}

