// CodeEditorView.swift
// Editor body (todo: 編輯器本體): a `UITextView` wrapper (`UIViewRepresentable`)
// with a line-number gutter, monospaced font, auto-indent, and the custom
// keyboard attached via `inputView` (Phase 3). Pure UIKit inside SwiftUI —
// the text view is the direct keyboard target (UIKeyInput), so a keypress
// never round-trips through the binding (same pattern as KeyboardTestScreen).

import SwiftUI
import UIKit
import Combine
import Cod3ToolCore

// MARK: - UITextView adapter

extension UITextView {
    /// Replace the text in an NSRange (UITextInput.replace takes a
    /// UITextRange, so convert via document positions).
    func replaceText(in range: NSRange, with replacement: String) {
        guard let start = position(from: beginningOfDocument, offset: range.location),
              let end = position(from: beginningOfDocument, offset: range.location + range.length),
              let textRange = textRange(from: start, to: end)
        else { return }
        replace(textRange, withText: replacement)
    }
}

// The `UITextView: KeyboardTextEditing` conformance (text / cursorLocation /
// moveCursor) already exists in KeyboardTestScreen.swift — no duplicate here.

// MARK: - CodeEditorView

/// Editor body for the file tabs: monospaced text with a line-number gutter,
/// auto-indent (Enter re-indents, Tab/Shift-Tab indent/outdent), and the
/// in-app custom keyboard attached as the text view's `inputView`.
public struct CodeEditorView: UIViewRepresentable {
    @Binding var text: String
    @Binding var cursorPosition: Int
    /// Exposes the underlying text view so the host can focus it, scroll it,
    /// or run editor-app actions on it.
    @Binding var textView: UITextView?
    /// Path of the file being edited; drives syntax-highlight language detection
    /// (.swift / .md / .html / .json / .txt). Empty = no highlighting.
    var filePath: String = ""

    /// Creates the editor view.
    public init(text: Binding<String>,
                cursorPosition: Binding<Int>,
                textView: Binding<UITextView?>,
                filePath: String = "") {
        self._text = text
        self._cursorPosition = cursorPosition
        self._textView = textView
        self.filePath = filePath
    }

    // MARK: UIViewRepresentable

    public func makeUIView(context: Context) -> EditorContainerView {
        let container = EditorContainerView()
        let tv = UITextView()
        tv.delegate = context.coordinator
        tv.backgroundColor = .clear
        tv.isScrollEnabled = true
        tv.autocorrectionType = .no
        tv.autocapitalizationType = .none
        tv.smartQuotesType = .no
        tv.smartDashesType = .no
        tv.smartInsertDeleteType = .no
        tv.spellCheckingType = .no
        tv.font = UIFont.monospacedSystemFont(ofSize: EditorFontSettings.fontSize(forPercent: EditorFontSettings.loadPercent()), weight: .regular)
        tv.textColor = .label
        tv.textContainerInset = UIEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        context.coordinator.textView = tv
        context.coordinator.gutter = container.gutter
        // Attach the in-app keyboard as the text view's inputView (Phase 3).
        let keyboard = KeyboardInputView(
            mode: .editor,
            text: $text,
            cursorPosition: $cursorPosition,
            onToolbarAction: { [weak tv] action in
                Self.handleToolbarAction(action, on: tv)
            },
            textEditor: tv
        )
        keyboard.attach(to: tv)
        container.setup(with: tv)
        textView = tv
        return container
    }

    public func updateUIView(_ uiView: EditorContainerView, context: Context) {
        if let tv = context.coordinator.textView {
            let size = EditorFontSettings.fontSize(forPercent: EditorFontSettings.loadPercent())
            if Double(tv.font?.pointSize ?? 0) != size {
                tv.font = UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
                context.coordinator.scheduleHighlight(tv)
            }
        }
        guard let tv = context.coordinator.textView, tv.text != text else { return }
        let selected = tv.selectedRange
        tv.text = text
        // Keep the cursor inside the new text when the change came from outside.
        let location = min(selected.location, text.count)
        tv.selectedRange = NSRange(location: location, length: 0)
        context.coordinator.scheduleHighlight(tv)
    }

    public func makeCoordinator() -> Coordinator { Coordinator(self) }

    // MARK: Toolbar actions

    /// Editor toolbar actions that are editor-app concerns: indent / outdent /
    /// tab / selectAll. Copy / paste / cut / undo / redo go through the system
    /// pasteboard and UITextView's undo manager (same as KeyboardTestScreen).
    static func handleToolbarAction(_ action: KeyboardToolbar.ToolbarAction, on tv: UITextView?) {
        guard let tv else { return }
        switch action {
        case .indent:
            indentSelection(tv)
        case .outdent:
            outdentSelection(tv)
        case .tab:
            tv.insertText("\t")
        case .selectAll:
            tv.selectAll(nil)
        default:
            TextInputView.handleToolbarAction(action, on: tv)
        }
    }

    /// Insert one indent unit (4 spaces) at the cursor, or indent every
    /// selected line.
    static func indentSelection(_ tv: UITextView) {
        let range = tv.selectedRange
        if range.length == 0 {
            tv.insertText(String(repeating: " ", count: 4))
            return
        }
        transformLines(tv, range: range) { line in String(repeating: " ", count: 4) + line }
    }

    /// Remove up to 4 leading spaces from every selected line (or the current
    /// line when there is no selection).
    static func outdentSelection(_ tv: UITextView) {
        let range = tv.selectedRange
        if range.length == 0 {
            let location = tv.selectedRange.location
            let text = tv.text as NSString
            var lineStart = location
            while lineStart > 0 && text.character(at: lineStart - 1) != 10 { lineStart -= 1 }
            var spaces = 0
            while spaces < 4, lineStart + spaces < text.length,
                  text.character(at: lineStart + spaces) == 32 { spaces += 1 }
            if spaces > 0 {
                tv.selectedRange = NSRange(location: lineStart, length: spaces)
                tv.deleteBackward()
            }
            return
        }
        transformLines(tv, range: range) { line in
            var characters = Array(line)
            var removed = 0
            while removed < 4, removed < characters.count, characters[removed] == " " {
                removed += 1
            }
            return String(characters.dropFirst(removed))
        }
    }

    /// Replace each line covered by `range` with `transform(line)`.
    private static func transformLines(_ tv: UITextView,
                                       range: NSRange,
                                       transform: (String) -> String) {
        let text = tv.text as NSString
        guard text.length > 0 else { return }
        // Expand the selection to whole lines.
        var lineStart = range.location
        while lineStart > 0 && text.character(at: lineStart - 1) != 10 { lineStart -= 1 }
        var lineEnd = range.location + range.length
        while lineEnd < text.length && text.character(at: lineEnd) != 10 { lineEnd += 1 }
        let block = text.substring(with: NSRange(location: lineStart, length: lineEnd - lineStart))
        let transformed = block.components(separatedBy: "\n").map(transform).joined(separator: "\n")
        tv.replaceText(in: range, with: transformed)
    }
}

// MARK: - Coordinator

extension CodeEditorView {
    /// UITextViewDelegate: keeps the bindings in sync, scrolls the active line
    /// above the keyboard, and implements auto-indent on Enter.
    public final class Coordinator: NSObject, UITextViewDelegate {
        var parent: CodeEditorView
        weak var textView: UITextView?
        weak var gutter: LineNumberGutterView?

        /// Syntax highlighting (todo: 語法高亮). Small files: whole document
        /// highlighted locally; large files (> 200 KB): only the visible line
        /// range, recomputed on scroll (scrolled-away ranges fall back to plain
        /// text). Debounced so typing never waits on a full re-highlight.
        private let highlighter = HighlightEngine()
        private var highlightWork: DispatchWorkItem?

        /// Keyboard-aware scrolling: `KeyboardInsetMonitor` publishes the full
        /// keyboard height; whenever the keyboard appears or moves, keep the
        /// active line visible above it (same as TextInputView).
        private var insetCancellable: AnyCancellable?

        init(_ parent: CodeEditorView) {
            self.parent = parent
            super.init()
            insetCancellable = KeyboardInsetMonitor.shared.$inset
                .removeDuplicates()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] inset in
                    guard inset > 0, let textView = self?.textView else { return }
                    textView.scrollRangeToVisible(textView.selectedRange)
                }
        }

        /// Debounced re-highlight (0.3 s after the last change).
        func scheduleHighlight(_ tv: UITextView) {
            highlightWork?.cancel()
            let work = DispatchWorkItem { [weak self, weak tv] in
                guard let self, let tv else { return }
                self.applyHighlight(tv)
            }
            highlightWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
        }

        /// Apply highlight spans to the text view's storage.
        func applyHighlight(_ tv: UITextView) {
            let language = HighlightLanguage.detect(path: parent.filePath)
            guard language != .plain, tv.textStorage.length > 0 else { return }
            let full = NSRange(location: 0, length: tv.textStorage.length)
            let spans: [HighlightSpan]
            if HighlightPolicy.isLarge(byteCount: tv.text.utf8.count) {
                // Large file: only the visible range, plus a margin.
                let lineHeight = tv.font?.lineHeight ?? 17
                let first = max(0, Int(tv.contentOffset.y / lineHeight) - 5)
                let last = first + Int(tv.bounds.height / lineHeight) + 10
                spans = highlighter.visibleSpans(text: tv.text,
                                                language: language,
                                                firstLine: first,
                                                lastLine: last,
                                                useRemote: false)
            } else {
                spans = highlighter.spans(for: tv.text, language: language)
            }
            tv.textStorage.beginEditing()
            tv.textStorage.removeAttribute(.foregroundColor, range: full)
            tv.textStorage.addAttribute(.foregroundColor, value: UIColor.label, range: full)
            for span in spans where NSMaxRange(span.range) <= full.length {
                tv.textStorage.addAttribute(.foregroundColor,
                                           value: Self.color(span.kind),
                                           range: span.range)
            }
            tv.textStorage.endEditing()
            tv.typingAttributes = [
                .font: tv.font ?? UIFont.monospacedSystemFont(ofSize: 14, weight: .regular),
                .foregroundColor: UIColor.label,
            ]
        }

        /// Map token kinds to colors.
        static func color(_ kind: HighlightTokenKind) -> UIColor {
            switch kind {
            case .keyword: return .systemPurple
            case .string: return .systemRed
            case .comment: return .systemGray
            case .number: return .systemBlue
            case .tag: return .systemPurple
            case .attribute: return .systemTeal
            case .heading: return .systemOrange
            case .key: return .systemBlue
            }
        }

        public func textViewDidChange(_ textView: UITextView) {
            parent.text = textView.text
            parent.cursorPosition = textView.selectedRange.location
            // Continuous scroll while typing: keep the active line above the
            // keyboard, and refresh the line numbers.
            textView.scrollRangeToVisible(textView.selectedRange)
            gutter?.setNeedsDisplay()
            scheduleHighlight(textView)
        }

        /// Keep the line numbers in sync while scrolling.
        public func scrollViewDidScroll(_ scrollView: UIScrollView) {
            gutter?.setNeedsDisplay()
        }

        /// Large files: when scrolling stops, highlight the newly visible
        /// segment and unload the scrolled-away one back to plain text.
        public func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            scheduleHighlightForScroll()
        }

        public func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate { scheduleHighlightForScroll() }
        }

        private func scheduleHighlightForScroll() {
            guard let tv = textView else { return }
            scheduleHighlight(tv)
        }

        /// Auto-indent: Enter re-indents the new line to the previous line's
        /// leading whitespace, plus one extra level (4 spaces) after an
        /// opening bracket `{ ( [`.
        public func textView(_ textView: UITextView,
                             shouldChangeTextIn range: NSRange,
                             replacementText text: String) -> Bool {
            guard text == "\n" else { return true }
            let current = textView.text as NSString
            let location = range.location
            // Leading whitespace of the current line.
            var lineStart = location
            while lineStart > 0 && current.character(at: lineStart - 1) != 10 { lineStart -= 1 }
            var indent = 0
            while lineStart + indent < current.length,
                  current.character(at: lineStart + indent) == 32 { indent += 1 }
            // One extra level after an opening bracket.
            var extra = 0
            if location > 0 {
                let last = current.character(at: location - 1)
                if last == 0x7B || last == 0x28 || last == 0x5B { extra = 4 }
            }
            let inserted = String(repeating: " ", count: indent + extra)
            textView.replaceText(in: range, with: "\n" + inserted)
            return false
        }
    }
}

// MARK: - EditorContainerView

/// Holds the line-number gutter next to the editor text view and keeps the
/// gutter scrolled in sync with the text view.
public final class EditorContainerView: UIView {
    let gutter = LineNumberGutterView()
    private weak var textView: UITextView?

    func setup(with textView: UITextView) {
        self.textView = textView
        gutter.textView = textView
        addSubview(gutter)
        addSubview(textView)
        gutter.translatesAutoresizingMaskIntoConstraints = false
        textView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            gutter.topAnchor.constraint(equalTo: topAnchor),
            gutter.bottomAnchor.constraint(equalTo: bottomAnchor),
            gutter.leadingAnchor.constraint(equalTo: leadingAnchor),
            gutter.widthAnchor.constraint(equalToConstant: 44),
            textView.topAnchor.constraint(equalTo: topAnchor),
            textView.bottomAnchor.constraint(equalTo: bottomAnchor),
            textView.leadingAnchor.constraint(equalTo: gutter.trailingAnchor),
            textView.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }
}

// MARK: - LineNumberGutterView

/// Draws right-aligned line numbers next to the editor text view, scrolled in
/// sync with it. Uses the same monospaced font and line height as the editor.
final class LineNumberGutterView: UIView {
    weak var textView: UITextView?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var font: UIFont { textView?.font ?? .monospacedSystemFont(ofSize: 14, weight: .regular) }

    override func draw(_ rect: CGRect) {
        guard let textView else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: UIColor.secondaryLabel,
        ]
        let text = textView.text as NSString
        let lineCount = 1 + (text.length == 0 ? 0 : text.components(separatedBy: "\n").count - 1)
        let lineHeight = font.lineHeight
        // First visible line, based on the text view's scroll offset.
        let insetTop = textView.textContainerInset.top
        let firstLine = max(0, Int(textView.contentOffset.y / lineHeight))
        let lastLine = min(lineCount - 1, firstLine + Int(bounds.height / lineHeight) + 1)
        guard firstLine <= lastLine else { return }
        for line in firstLine...lastLine {
            let y = CGFloat(line) * lineHeight - textView.contentOffset.y + insetTop
            let number = "\(line + 1)" as NSString
            let size = number.size(withAttributes: attributes)
            number.draw(at: CGPoint(x: bounds.width - size.width - 6, y: y),
                       withAttributes: attributes)
        }
    }
}