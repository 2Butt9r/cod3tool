import SwiftUI
import UIKit
import Combine

// MARK: - KeyboardInputView

/// Attaches the in-app custom keyboard to a text view via `inputView`,
/// instead of a system keyboard extension.
///
/// No keyboard-extension target and no `RequestsOpenAccess` (full access)
/// permission are needed: the keyboard is a plain `UIView` hosted by a
/// `UIHostingController` inside the app process, so it can read and write
/// the bound `String` directly.
///
/// Subclasses `UIInputView` so we can report the *total* keyboard height
/// (key body + toolbar row) to the system via `inputViewHeight`. The system
/// sizes the keyboard window to that height, so every keyboard-driven inset
/// (UITextView's automatic content inset, SwiftUI's keyboard safe area)
/// equals the keyboard height *including the toolbar* — the editor /
/// terminal content area always ends exactly at the top of the keyboard,
/// and the inset goes back to zero when the keyboard hides.
public final class KeyboardInputView: UIInputView {
    /// The keyboard mode (editor/terminal) this input view was created with.
    public let mode: KeyboardMode

    /// The hosting controller for the SwiftUI `KeyboardView`.
    private var hosting: UIHostingController<AnyView>?

    /// The text view this keyboard is attached to (weak: the text view
    /// owns us through its `inputView` property).
    private weak var attachedView: UIView?

    /// Bridge so the SwiftUI binding can read the current text from UIKit.
    private let textBridge: TextBridge

    /// Keeps the custom keyboard hidden while a hardware keyboard is
    /// connected (physical keys should reach the focused view directly).
    private var cancellables = Set<AnyCancellable>()

    /// `true` while we deliberately detached ourselves because a hardware
    /// keyboard is connected (so `didMoveToWindow` does not drop the
    /// attachment and we can re-attach on disconnect).
    private var hardwareKeyboardDetached = false

    public init(
        mode: KeyboardMode,
        text: Binding<String>,
        cursorPosition: Binding<Int>,
        onCursorMove: ((_ deltaX: Int, _ deltaY: Int) -> Void)? = nil,
        onToolbarAction: ((KeyboardToolbar.ToolbarAction) -> Void)? = nil,
        textEditor: KeyboardTextEditing? = nil
    ) {
        let bridge = TextBridge(wrapped: text)
        self.mode = mode
        self.textBridge = bridge
        super.init(frame: .zero)
        self.hosting = UIHostingController(rootView: AnyView(
            KeyboardView(
                text: bridge.binding,
                cursorPosition: cursorPosition,
                mode: mode,
                onCursorMove: onCursorMove,
                onToolbarAction: { action in
                    if action == .dismiss {
                        DispatchQueue.main.async { [weak self] in
                            self?.dismissKeyboard()
                        }
                    } else {
                        // Every other toolbar action (copy / paste / esc /
                        // Ctrl+C / arrows / …) is delivered to the host so
                        // the editor or terminal can act on it.
                        onToolbarAction?(action)
                    }
                },
                textEditor: textEditor
            )
        ))
        backgroundColor = .clear

        // Hardware keyboard connected → hide the custom keyboard so the
        // physical keys reach the focused view; restore it on disconnect.
        HardwareKeyboardMonitor.shared.$isHardwareKeyboardConnected
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] connected in
                self?.applyHardwareKeyboardState(connected)
            }
            .store(in: &cancellables)
        applyHardwareKeyboardState(HardwareKeyboardMonitor.shared.isHardwareKeyboardConnected)

        guard let view = hosting?.view else { return }
        view.backgroundColor = .clear
        addSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: topAnchor),
            view.bottomAnchor.constraint(equalTo: bottomAnchor),
            view.leadingAnchor.constraint(equalTo: leadingAnchor),
            view.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Attach this keyboard as the `inputView` of a text view.
    /// Works for `UITextView` and SwiftTerm's `TerminalView` (both are `UIView`).
    public func attach(to view: UIView) {
        attachedView = view
        hardwareKeyboardDetached = false
        setInputView(self)
        applyHardwareKeyboardState(HardwareKeyboardMonitor.shared.isHardwareKeyboardConnected)
    }

    /// Report the full keyboard height (key body + toolbar row) to the system.
    /// The system sizes the keyboard window to this value, so every
    /// keyboard-driven inset (UITextView's automatic content inset,
    /// SwiftUI's keyboard safe area) equals the keyboard height *including
    /// the toolbar*, and goes back to zero when the keyboard hides.
    public var inputViewHeight: CGFloat {
        let screen = (window ?? attachedView?.window)?.screen ?? UIScreen.main
        return Self.totalHeight(forWidth: screen.bounds.width, height: screen.bounds.height)
    }

    /// Total on-screen height of the custom keyboard, mirroring exactly the
    /// layout `KeyboardView` produces: toolbar row + 3 key rows + bottom row,
    /// plus margins and gaps. (Portrait and landscape both stack the toolbar
    /// above the key body.)
    static func totalHeight(forWidth width: CGFloat, height: CGFloat) -> CGFloat {
        let m = KeyboardMetrics(width: width)
        // In landscape the whole body (toolbar included) is laid out with
        // the narrower `lm` metrics (full width minus margins and one gap)
        // — mirror KeyboardView exactly.
        let km = width > height
            ? KeyboardMetrics(width: width - 2 * m.margin - m.gap)
            : m
        // EditorToolbar / TerminalToolbar add 4pt vertical padding around
        // the keyHeight row.
        let toolbarRow = km.toolbarKeyHeight + 8
        let keyRows = 3 * km.keyHeight + 2 * km.gap
        let bottomRow = km.bottomKeyHeight
        return 2 * m.margin + toolbarRow + m.gap + keyRows + m.gap + bottomRow
    }

    /// While a hardware keyboard is connected, detach the custom keyboard
    /// from the view so it stays hidden (the view keeps first-responder
    /// status, so physical keys still reach it). Re-attach on disconnect.
    private func applyHardwareKeyboardState(_ connected: Bool) {
        guard let view = attachedView else { return }
        if connected {
            hardwareKeyboardDetached = true
            setInputView(nil)
        } else {
            hardwareKeyboardDetached = false
            setInputView(self)
        }
    }

    /// UIView.inputView is get-only; UITextView/UITextField override it
    /// as settable. Other first responders (SwiftTerm's TerminalView) get
    /// it through their setter if they provide one.
    private func setInputView(_ value: UIView?) {
        guard let view = attachedView else { return }
        if let textView = view as? UITextView {
            textView.inputView = value
        } else if let textField = view as? UITextField {
            textField.inputView = value
        } else if view.responds(to: Selector(("setInputView:"))) {
            view.perform(Selector(("setInputView:")), with: value)
        }
        if view.isFirstResponder {
            view.reloadInputViews()
        }
    }

    /// Hide the keyboard (same effect as the toolbar's 收起 button).
    /// The `inputView` stays attached, so `becomeFirstResponder()` can show it again.
    public func dismissKeyboard() {
        attachedView?.resignFirstResponder()
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        // Losing the window while deliberately detached (hardware keyboard
        // connected) is expected — keep the attachment so we can re-attach.
        if window == nil && !hardwareKeyboardDetached {
            attachedView = nil
        }
    }
}

// MARK: - TextBridge

/// Adapts a `Binding<String>` to a fresh `Binding` that can be created
/// outside of a SwiftUI view body (needed for `UIHostingController`).
final class TextBridge: ObservableObject {
    private let wrapped: Binding<String>
    init(wrapped: Binding<String>) {
        self.wrapped = wrapped
    }

    var binding: Binding<String> {
        Binding(
            get: { [wrapped] in wrapped.wrappedValue },
            set: { [wrapped] in wrapped.wrappedValue = $0 }
        )
    }
}
