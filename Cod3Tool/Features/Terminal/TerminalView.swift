import SwiftUI
import UIKit
import SwiftTerm
import Cod3ToolSSH
import Combine

/// Adapts the terminal session to `KeyboardTextEditing`: keypresses go
/// straight to the PTY (no binding round-trip), and backspace sends DEL (0x7F)
/// directly — the old binding path never delivered deletes in terminal mode.
final class TerminalTextEditor: KeyboardTextEditing {
    private let session: TerminalSessionProviding
    init(session: TerminalSessionProviding) {
        self.session = session
    }

    var text: String { "" }
    var cursorLocation: Int { 0 }

    func insertText(_ string: String) {
        write(string)
    }

    func deleteBackward() {
        write("\u{7F}")
    }

    func moveCursor(deltaX: Int, deltaY: Int) {
        var s = ""
        if deltaX > 0 { s += String(repeating: "\u{1B}[C", count: deltaX) }
        else if deltaX < 0 { s += String(repeating: "\u{1B}[D", count: -deltaX) }
        if deltaY > 0 { s += String(repeating: "\u{1B}[B", count: deltaY) }
        else if deltaY < 0 { s += String(repeating: "\u{1B}[A", count: -deltaY) }
        write(s)
    }

    private func write(_ s: String) {
        guard !s.isEmpty else { return }
        Task {
            try? await session.write(Data(s.utf8))
        }
    }
}

/// A SwiftUI wrapper around SwiftTerm's TerminalView, bridged to a TerminalSession.
public struct TerminalView: UIViewRepresentable {
    let session: TerminalSessionProviding

    public init(session: TerminalSessionProviding) {
        self.session = session
    }

    // MARK: - Coordinator

    /// Holds the session reference so `dismantleUIView` can disconnect it.
    /// Also forwards custom-keyboard input (via `inputView`) to the PTY.
    public final class Coordinator: NSObject, TerminalViewDelegate {
        let session: TerminalSessionProviding
        weak var terminalView: SwiftTerm.TerminalView?
        private var lastInput = ""

        /// Output throttle (todo: 效能): shell output is coalesced and fed
        /// to SwiftTerm at most every ~33ms (or immediately once 64KB is
        /// buffered), so cat of a huge file cannot flood the main thread
        /// with one feed per network chunk.
        private var outputBuffer = Data()
        private var flushScheduled = false
        static let flushInterval: TimeInterval = 0.033
        static let flushByteLimit = 64 * 1024

        /// Buffer one output chunk; flush now if large, else schedule.
        /// Main-thread only (callers dispatch to main first).
        func enqueueOutput(_ data: Data) {
            outputBuffer.append(data)
            if outputBuffer.count >= Self.flushByteLimit {
                flushOutput()
            } else if !flushScheduled {
                flushScheduled = true
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.flushInterval) { [weak self] in
                    self?.flushScheduled = false
                    self?.flushOutput()
                }
            }
        }

        /// Feed all buffered output to the terminal in one call.
        func flushOutput() {
            guard !outputBuffer.isEmpty, let tv = terminalView else {
                outputBuffer.removeAll(keepingCapacity: true)
                return
            }
            let chunk = outputBuffer
            outputBuffer.removeAll(keepingCapacity: true)
            tv.feed(byteArray: ArraySlice([UInt8](chunk)))
        }
        private var insetCancellable: AnyCancellable?

        init(session: TerminalSessionProviding) {
            self.session = session
            super.init()
            // Keyboard-aware scrolling: `KeyboardInsetMonitor` publishes the
            // full keyboard height (body + toolbar, because `KeyboardInputView`
            // reports it via `UIInputView.inputViewHeight`). The terminal
            // container is already compressed above the keyboard and SwiftTerm
            // has resized the PTY — just keep the input line (bottom of the
            // terminal) visible above the keyboard.
            insetCancellable = KeyboardInsetMonitor.shared.$inset
                .removeDuplicates()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] inset in
                    guard inset > 0, let tv = self?.terminalView else { return }
                    let bottom = tv.contentSize.height - tv.bounds.height
                    if bottom > 0 {
                        tv.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
                    }
                }
        }

        // MARK: TerminalViewDelegate

        public func send(source: SwiftTerm.TerminalView, data: ArraySlice<UInt8>) {
            let bytes = Data(data)
            Task { try? await session.write(bytes) }
        }

        public func sizeChanged(source: SwiftTerm.TerminalView, newCols: Int, newRows: Int) {
            Task {
                try? await session.resize(cols: UInt16(max(1, newCols)), rows: UInt16(max(1, newRows)))
            }
        }

        public func setTerminalTitle(source: SwiftTerm.TerminalView, title: String) {}
        public func hostCurrentDirectoryUpdate(source: SwiftTerm.TerminalView, directory: String?) {}
        public func scrolled(source: SwiftTerm.TerminalView, position: Double) {}
        public func rangeChanged(source: SwiftTerm.TerminalView, startY: Int, endY: Int) {}

        public func requestOpenLink(source: SwiftTerm.TerminalView, link: String, params: [String: String]) {
            if let url = URL(string: link) {
                UIApplication.shared.open(url)
            }
        }

        public func clipboardCopy(source: SwiftTerm.TerminalView, content: Data) {
            UIPasteboard.general.string = String(decoding: content, as: UTF8.self)
        }

        /// Called by the custom keyboard's text binding. The getter always
        /// returns "", so each keystroke arrives as a single-character diff,
        /// and deletes arrive as a shrinking string — forward both to the PTY.
        func sendInput(_ newValue: String) {
            let old = lastInput
            lastInput = newValue
            if newValue.hasSuffix(old) {
                send(String(newValue.dropFirst(old.count)))
            } else if old.hasPrefix(newValue) {
                send(String(repeating: "\u{7F}", count: old.count - newValue.count))
            } else {
                send(newValue)
            }
        }

        /// Touchpad cursor movement from the space key → arrow-key escape sequences.
        func sendCursorMove(_ deltaX: Int, _ deltaY: Int) {
            var s = ""
            if deltaX > 0 { s += String(repeating: "\u{1B}[C", count: deltaX) }
            else if deltaX < 0 { s += String(repeating: "\u{1B}[D", count: -deltaX) }
            if deltaY > 0 { s += String(repeating: "\u{1B}[B", count: deltaY) }
            else if deltaY < 0 { s += String(repeating: "\u{1B}[A", count: -deltaY) }
            send(s)
        }

        private func send(_ s: String) {
            guard !s.isEmpty else { return }
            Task {
                try? await session.write(Data(s.utf8))
            }
        }
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(session: session)
    }

    // MARK: - UIViewRepresentable

    public func makeUIView(context: Context) -> SwiftTerm.TerminalView {
        let terminalView = SwiftTerm.TerminalView()

        terminalView.terminalDelegate = context.coordinator

        // Dark background
        terminalView.nativeBackgroundColor = .black
        terminalView.nativeForegroundColor = .white

        // Monospaced font sized by the user's Terminal font scale setting
        // (100% = Menlo 14pt base; see TerminalFontSettings).
        let font = Self.makeTerminalFont(size: TerminalFontSettings.fontSize(
            forPercent: TerminalFontSettings.loadPercent()))
        terminalView.font = font

        // Shell output → feed into terminal view on main thread
        let coordinator = context.coordinator
        session.onOutput = { data in
            DispatchQueue.main.async {
                coordinator.enqueueOutput(data)
            }
        }

        // Process exited → show exit code
        session.onExit = { code in
            DispatchQueue.main.async {
                coordinator.flushOutput()
                let message = "Process exited with code \(code)\n"
                terminalView.feed(byteArray: ArraySlice([UInt8](message.utf8)))
            }
        }

        // Attach the in-app custom keyboard via `inputView`
        // (not a system keyboard extension — no full-access permission needed).
        // The session adapter is the direct edit target: keypresses and
        // backspace (DEL) go straight to the PTY, no binding round-trip.
        let keyboard = KeyboardInputView(
            mode: .terminal,
            text: Binding(
                get: { "" },
                set: { newValue in context.coordinator.sendInput(newValue) }
            ),
            cursorPosition: .constant(0),
            onCursorMove: { dx, dy in context.coordinator.sendCursorMove(dx, dy) },
            onToolbarAction: { action in
                Self.handleToolbarAction(action, terminalView: terminalView, session: session)
            },
            textEditor: TerminalTextEditor(session: session)
        )
        keyboard.attach(to: terminalView)

        // Keyboard-aware bottom inset: the keyboard safe area already
        // compresses this view above the full keyboard (body + toolbar, per
        // `KeyboardInputView`'s reported `inputViewHeight`), and the inset
        // returns to zero when the keyboard hides. The Coordinator subscribes
        // to `KeyboardInsetMonitor` to keep the input line visible.
        context.coordinator.terminalView = terminalView

        return terminalView
    }

    public func updateUIView(_ uiView: SwiftTerm.TerminalView, context: Context) {
        // Apply the current Terminal font scale setting live (settings screen
        // +/- buttons change the stored percent; SwiftUI re-runs updateUIView
        // when the view is re-rendered after returning from settings).
        let targetSize = CGFloat(TerminalFontSettings.fontSize(
            forPercent: TerminalFontSettings.loadPercent()))
        if abs(uiView.font.pointSize - targetSize) > 0.5 {
            uiView.font = Self.makeTerminalFont(size: targetSize)
        }
    }

    /// Menlo at the given size, falling back to the system monospaced font.
    static func makeTerminalFont(size: Double) -> UIFont {
        UIFont(name: "Menlo", size: CGFloat(size))
            ?? UIFont.monospacedSystemFont(ofSize: CGFloat(size), weight: .regular)
    }

    /// Terminal toolbar actions: copy reads the SwiftTerm selection into the
    /// system pasteboard, paste / Esc / Ctrl+C / Ctrl+D / Tab / arrows write
    /// the matching bytes or escape sequences straight to the PTY.
    static func handleToolbarAction(
        _ action: KeyboardToolbar.ToolbarAction,
        terminalView: SwiftTerm.TerminalView,
        session: TerminalSessionProviding
    ) {
        var payload: Data?
        switch action {
        case .copy:
            terminalView.copy(nil)
        case .paste:
            payload = UIPasteboard.general.string?.data(using: .utf8)
        case .esc:
            payload = Data([0x1B])
        case .ctrlC:
            payload = Data([0x03])
        case .ctrlD:
            payload = Data([0x04])
        case .tab:
            payload = Data([0x09])
        case .arrowUp:
            payload = Data("\u{1B}[A".utf8)
        case .arrowDown:
            payload = Data("\u{1B}[B".utf8)
        case .arrowLeft:
            payload = Data("\u{1B}[D".utf8)
        case .arrowRight:
            payload = Data("\u{1B}[C".utf8)
        default:
            break // copy handled above; ctrl / dismiss / … need no PTY bytes here
        }
        if let payload {
            Task { try? await session.write(payload) }
        }
    }

    public static func dismantleUIView(_ uiView: SwiftTerm.TerminalView, coordinator: Coordinator) {
        Task {
            await coordinator.session.disconnect()
        }
    }
}
