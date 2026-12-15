import SwiftUI
import SwiftTerm
import Cod3ToolSSH

/// A SwiftUI wrapper around SwiftTerm's TerminalView, bridged to a TerminalSession.
public struct TerminalView: UIViewRepresentable {
    let session: TerminalSession

    public init(session: TerminalSession) {
        self.session = session
    }

    // MARK: - Coordinator

    /// Holds the session reference so `dismantleUIView` can disconnect it.
    final class Coordinator {
        let session: TerminalSession
        init(session: TerminalSession) {
            self.session = session
        }
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(session: session)
    }

    // MARK: - UIViewRepresentable

    public func makeUIView(context: Context) -> SwiftTerm.TerminalView {
        let terminalView = SwiftTerm.TerminalView()

        // Dark background
        terminalView.backgroundColor = .black

        // Monospaced font (Menlo 14pt, fallback to system monospaced)
        let font = UIFont(name: "Menlo", size: 14)
            ?? UIFont.monospacedSystemFont(ofSize: 14, weight: .regular)
        terminalView.font = font
        terminalView.textColor = .white

        // User typed text → write to session
        terminalView.onTerminalOutput = { text in
            Task {
                self.session.write(Data(text.utf8))
            }
        }

        // Terminal resized → resize PTY
        terminalView.onTerminalResize = { rows, cols in
            Task {
                self.session.resize(cols: UInt16(cols), rows: UInt16(rows))
            }
        }

        // Shell output → feed into terminal view on main thread
        session.onOutput = { data in
            DispatchQueue.main.async {
                terminalView.feed(data)
            }
        }

        // Process exited → show exit code
        session.onExit = { code in
            DispatchQueue.main.async {
                let message = "Process exited with code \(code)\n"
                terminalView.feed(Data(message.utf8))
            }
        }

        return terminalView
    }

    public func updateUIView(_ uiView: SwiftTerm.TerminalView, context: Context) {
        // No updates needed — terminal state is managed by the session.
    }

    public static func dismantleUIView(_ uiView: SwiftTerm.TerminalView, coordinator: Coordinator) {
        Task {
            coordinator.session.disconnect()
        }
    }
}
