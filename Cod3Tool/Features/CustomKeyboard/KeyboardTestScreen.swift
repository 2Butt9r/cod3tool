import SwiftUI
import UIKit

// MARK: - TextInputView

/// A UITextView wrapper that binds to a String and tracks cursor position.
struct TextInputView: UIViewRepresentable {
    @Binding var text: String
    @Binding var cursorPosition: Int

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.font = UIFont(name: "Menlo", size: 14)
        tv.delegate = context.coordinator
        tv.backgroundColor = .clear
        tv.isScrollEnabled = true
        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        if uiView.text != text {
            uiView.text = text
        }
        uiView.scrollRangeToVisible(NSRange(location: text.count, length: 0))
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    class Coordinator: NSObject, UITextViewDelegate {
        var parent: TextInputView
        init(_ parent: TextInputView) { self.parent = parent }

        func textViewDidChange(_ textView: UITextView) {
            parent.text = textView.text
            parent.cursorPosition = textView.selectedRange.location
        }
    }
}

// MARK: - KeyboardTestScreen

/// Spike 6: test screen showing the custom keyboard below a text input.
public struct KeyboardTestScreen: View {
    @State private var text: String = ""
    @State private var cursorPosition: Int = 0
    @State private var keyboardMode: KeyboardMode = .editor
    @State private var showKeyboard: Bool = true
    @State private var actionLog: [String] = []
    @State private var undoStack: [String] = []
    @State private var redoStack: [String] = []

    public init() {}

    public var body: some View {
        VStack(spacing: 0) {
            topBar
            textArea
            if showKeyboard {
                KeyboardView(text: $text, cursorPosition: $cursorPosition, mode: keyboardMode)
            }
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

            Button(action: { showKeyboard.toggle() }) {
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
        TextInputView(text: $text, cursorPosition: $cursorPosition)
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
