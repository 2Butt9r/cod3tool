import SwiftUI
import UIKit
import Combine

// MARK: - UITextView adapter

/// UITextView is the direct keyboard target: keypresses go straight through
/// UIKeyInput (insertText / deleteBackward) with no binding round-trip, so a
/// keypress never triggers a full-file recompute.
extension UITextView: KeyboardTextEditing {
    /// `UITextInput.text` is `String?`, which cannot witness the protocol's
    /// non-optional `String` requirement — provide it via `attributedText`
    /// (same value, no shadowing recursion).
    public var text: String {
        get { attributedText.string }
        set {
            // Preserve current typing attributes (font/color) so assigning
            // plain text does not reset the editor appearance.
            attributedText = NSAttributedString(string: newValue, attributes: typingAttributes)
        }
    }

    public var cursorLocation: Int { selectedRange.location }

    public func moveCursor(deltaX: Int, deltaY: Int) {
        var location = selectedRange.location
        if deltaX != 0 {
            location = max(0, min(location + deltaX, text.count))
        }
        if deltaY != 0 {
            let lines = text.components(separatedBy: "\n")
            var offsets: [Int] = []
            var acc = 0
            for line in lines {
                offsets.append(acc)
                acc += line.count + 1
            }
            var line = 0
            var col = location
            for (i, len) in lines.enumerated() {
                if location <= offsets[i] + len.count {
                    line = i
                    col = location - offsets[i]
                    break
                }
            }
            let targetLine = max(0, min(line + deltaY, lines.count - 1))
            let targetCol = min(col, lines[targetLine].count)
            location = offsets[targetLine] + targetCol
        }
        selectedRange = NSRange(location: location, length: 0)
    }
}

// MARK: - TextInputView

/// A UITextView wrapper that binds to a String and tracks cursor position.
///
/// The custom keyboard is attached via `inputView` (see `KeyboardInputView`),
/// not as a system keyboard extension — no full-access permission needed.
struct TextInputView: UIViewRepresentable {
    @Binding var text: String
    @Binding var cursorPosition: Int
    @Binding var textView: UITextView?
    var mode: KeyboardMode = .editor

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.font = UIFont(name: "Menlo", size: 14)
        tv.delegate = context.coordinator
        tv.backgroundColor = .clear
        tv.isScrollEnabled = true

        // Attach the in-app keyboard as the text view's inputView.
        // The text view is the direct edit target (UIKeyInput), so keypresses
        // do not round-trip through the binding.
        let keyboard = KeyboardInputView(
            mode: mode,
            text: $text,
            cursorPosition: $cursorPosition,
            onToolbarAction: { [weak tv] action in
                Self.handleToolbarAction(action, on: tv)
            },
            textEditor: tv
        )
        keyboard.attach(to: tv)

        textView = tv
        return tv
    }

    /// Editor toolbar actions: copy / paste / cut / Tab go through the
    /// system pasteboard and UIKeyInput, undo / redo through UITextView's
    /// built-in undo manager — the same behavior as the iOS keyboard.
    static func handleToolbarAction(_ action: KeyboardToolbar.ToolbarAction, on tv: UITextView?) {
        guard let tv else { return }
        switch action {
        case .copy:
            UIPasteboard.general.string = tv.selectedRange.length > 0
                ? (tv.text as NSString).substring(with: tv.selectedRange)
                : tv.text
        case .cut:
            UIPasteboard.general.string = tv.selectedRange.length > 0
                ? (tv.text as NSString).substring(with: tv.selectedRange)
                : tv.text
            if tv.selectedRange.length > 0 {
                tv.deleteBackward()
            }
        case .paste:
            if let pasted = UIPasteboard.general.string {
                tv.insertText(pasted)
            }
        case .tab:
            tv.insertText("\t")
        case .undo:
            tv.undoManager?.undo()
        case .redo:
            tv.undoManager?.redo()
        default:
            break // save / selectAll / indent / … are editor-app concerns (Phase 4+)
        }
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        if uiView.text != text {
            uiView.text = text
        }
        uiView.scrollRangeToVisible(NSRange(location: text.count, length: 0))

        // Re-attach with the new mode when the test screen switches editor/terminal.
        if (uiView.inputView as? KeyboardInputView)?.mode != mode {
            let keyboard = KeyboardInputView(
                mode: mode,
                text: $text,
                cursorPosition: $cursorPosition,
                onToolbarAction: { [weak uiView] action in
                    Self.handleToolbarAction(action, on: uiView)
                },
                textEditor: uiView
            )
            keyboard.attach(to: uiView)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    class Coordinator: NSObject, UITextViewDelegate {
        var parent: TextInputView

        /// Keyboard-aware scrolling: `KeyboardInsetMonitor` publishes the full
        /// keyboard height (body + toolbar, because `KeyboardInputView`
        /// reports it via `UIInputView.inputViewHeight`). Whenever the
        /// keyboard appears or moves, keep the active line visible above it.
        private var insetCancellable: AnyCancellable?

        init(_ parent: TextInputView) {
            self.parent = parent
            super.init()
            insetCancellable = KeyboardInsetMonitor.shared.$inset
                .removeDuplicates()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] inset in
                    guard inset > 0, let textView = self?.parent.textView else { return }
                    textView.scrollRangeToVisible(textView.selectedRange)
                }
        }

        func textViewDidChange(_ textView: UITextView) {
            parent.text = textView.text
            parent.cursorPosition = textView.selectedRange.location
            // Continuous scroll while typing: keep the active line above the
            // keyboard (the bottom inset already equals the keyboard height
            // including the toolbar).
            textView.scrollRangeToVisible(textView.selectedRange)
        }
    }
}

// MARK: - KeyboardTestScreen

/// Spike 6: test screen showing the custom keyboard below a text input.
public struct KeyboardTestScreen: View {
    @State private var text: String = ""
    @State private var cursorPosition: Int = 0
    @State private var keyboardMode: KeyboardMode = .editor
    @State private var showKeyboard: Bool = false
    @State private var textView: UITextView?
    @State private var actionLog: [String] = []
    @State private var undoStack: [String] = []
    @State private var redoStack: [String] = []
    @ObservedObject private var hwKeyboard = HardwareKeyboardMonitor.shared

    public init() {}

    public var body: some View {
        VStack(spacing: 0) {
            topBar
            textArea
            actionLogArea
        }
    }

    // MARK: Top Bar

    private var topBar: some View {
        HStack {
            Picker("Mode", selection: $keyboardMode) {
                Text("Editor").tag(KeyboardMode.editor)
                Text("Terminal").tag(KeyboardMode.terminal)
            }
            .pickerStyle(.segmented)

            Spacer()

            if hwKeyboard.isHardwareKeyboardConnected {
                Label("實體鍵盤已連接", systemImage: "keyboard")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }

            Button(action: {
                if showKeyboard {
                    textView?.resignFirstResponder()
                } else {
                    textView?.becomeFirstResponder()
                }
                showKeyboard.toggle()
            }) {
                Image(systemName: showKeyboard ? "keyboard.hide" : "keyboard")
                    .font(.system(size: 16))
                    .frame(width: 44, height: 44)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    // MARK: Text Area

    private var textArea: some View {
        TextInputView(
            text: $text,
            cursorPosition: $cursorPosition,
            textView: $textView,
            mode: keyboardMode
        )
            .frame(maxHeight: 160)
            .padding(8)
            .background(Color(.systemGray6))
            .cornerRadius(6)
            .padding(.horizontal, 12)
    }

    // MARK: Action Log

    private var actionLogArea: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(actionLog.suffix(3), id: \.self) { entry in
                Text(entry)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.secondary)
            }
            if actionLog.isEmpty {
                Text("No toolbar actions yet")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
    }

    // MARK: Toolbar Action Handler

    /// Simulates a toolbar action (for testing since KeyboardView toolbar buttons have no callback yet).
    func handleToolbarAction(_ action: String) {
        switch action {
        case "undo":
            if let last = undoStack.popLast() {
                redoStack.append(text)
                text = last
                log("undo")
            }
        case "redo":
            if let next = redoStack.popLast() {
                undoStack.append(text)
                text = next
                log("redo")
            }
        case "save":
            log("saved")
        case "copy":
            UIPasteboard.general.string = text
            log("copy")
        case "paste":
            if let pasted = UIPasteboard.general.string {
                undoStack.append(text)
                redoStack.removeAll()
                let prefix = String(text.prefix(cursorPosition))
                let suffix = String(text.dropFirst(cursorPosition))
                text = prefix + pasted + suffix
                cursorPosition += pasted.count
                log("paste")
            }
        case "dismiss":
            showKeyboard = false
            log("dismiss")
        default:
            // Terminal actions: arrowUp, arrowDown, arrowLeft, arrowRight, esc, ctrlC
            log(action)
        }
    }

    private func log(_ message: String) {
        let timestamp = Date().formatted(.dateTime.hour().minute().second())
        actionLog.append("[\(timestamp)] \(message)")
        if actionLog.count > 10 {
            actionLog.removeFirst(actionLog.count - 10)
        }
    }
}

// MARK: - Preview

#Preview {
    KeyboardTestScreen()
}
