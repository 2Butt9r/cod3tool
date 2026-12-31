// TreeSitterHighlighter.swift
// tree-sitter-backed tokenizer (語法高亮 todo item, option A). Plugs into the
// `SyntaxTokenizer` protocol used by HighlightEngine, so the hybrid policy
// (small files local, large files visible-range) is unchanged.
//
// Covers .swift / .json / .html via tree-sitter grammars; .md / .txt fall back
// to RegexHighlighter in HighlightEngine (no tree-sitter grammar vendored for
// those, per the todo scope decision).
//
// API notes (verified against SwiftTreeSitter 0.9.x sources):
//   - module name is `TreeSitter` (SPM product), grammar packages expose
//     `tree_sitter_swift()` / `tree_sitter_json()` / `tree_sitter_html()`.
//   - `QueryCapture` exposes `nameComponents: [String]` (no `name` property);
//     the capture name is the first component.
//   - `QueryCursor.next()` yields `QueryMatch?`; each match has `captures`.
//   - Query highlights queries are shipped as .scm resources and loaded via
//     `Bundle.module` (Package.swift: resources: [.copy("Highlighting/queries")]).

import Foundation
import SwiftTreeSitter
import TreeSitterSwift
import TreeSitterJSON
import TreeSitterHTML

public final class TreeSitterHighlighter: SyntaxTokenizer, @unchecked Sendable {
    public let language: HighlightLanguage
    private let config: LanguageConfiguration
    private let lock = NSLock()

    /// Returns nil for languages without a vendored tree-sitter grammar
    /// (markdown / plain); callers fall back to RegexHighlighter.
    public init?(language: HighlightLanguage) {
        let ptr: OpaquePointer
        let file: String
        switch language {
        case .swift:
            ptr = tree_sitter_swift()
            file = "swift-highlights"
        case .json:
            ptr = tree_sitter_json()
            file = "json-highlights"
        case .html:
            ptr = tree_sitter_html()
            file = "html-highlights"
        case .markdown, .plain:
            return nil
        }
        guard let url = Bundle.module.url(forResource: file, withExtension: "scm", subdirectory: "queries")
                ?? Bundle.module.url(forResource: file, withExtension: "scm"),
              let data = try? Data(contentsOf: url),
              let query = try? Query(language: Language(ptr), data: data) else { return nil }
        self.language = language
        self.config = LanguageConfiguration(Language(ptr), name: file, queries: [.highlights: query])
    }

    deinit {
        // LanguageConfiguration/Query hold tree-sitter pointers; nothing to
        // free explicitly here (SwiftTreeSitter owns them via its wrappers).
    }

    public func tokenize(_ text: String) -> [HighlightSpan] {
        lock.lock()
        defer { lock.unlock() }
        let parser = Parser()
        guard (try? parser.setLanguage(config.language)) != nil,
              let tree = parser.parse(text),
              let query = config.queries[.highlights] else { return [] }
        var spans: [HighlightSpan] = []
        let cursor = query.execute(in: tree)
        while let match = cursor.next() {
            for cap in match.captures {
                let name = cap.nameComponents.first ?? ""
                if let kind = Self.kind(name) {
                    spans.append(HighlightSpan(range: cap.range, kind: kind))
                }
            }
        }
        return RegexHighlighter.deduplicate(spans)
    }

    /// Map a tree-sitter capture name (first component) to a HighlightTokenKind.
    static func kind(_ name: String) -> HighlightTokenKind? {
        let head = name.split(separator: ".").first.map(String.init) ?? name
        switch head {
        case "keyword", "type", "constructor", "operator":
            return .keyword
        case "string", "character", "escape":
            return .string
        case "comment":
            return .comment
        case "number", "float", "boolean", "constant":
            return .number
        case "tag":
            return .tag
        case "attribute", "property":
            return .attribute
        case "punctuation":
            return nil
        default:
            return nil
        }
    }
}