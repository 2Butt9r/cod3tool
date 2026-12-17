import SwiftUI

/// Pure state machine behind the custom keyboard: key output, Shift / caps
/// lock, layer switching (123 / #+=), long-press variants and toolbar action
/// routing. Kept free of any view code so it is unit-testable (see
/// `Tests/Cod3ToolAppTests/KeyboardSessionTests.swift`).
///
/// `KeyboardView` drives the UI from this object; the tests drive it
/// directly, so the two can never drift apart.
final class KeyboardSession: ObservableObject {
    // MARK: State

    @Published var layer: KeyboardLayer
    @Published var isShift = false
    @Published var isCapsLock = false
    @Published var isSymbolLayer2 = false
    @Published var variantChars: [String] = []
    @Published var showVariantPopup = false
    @Published var isTouchpadMode = false

    /// Where key events go (UITextView / terminal adapter), or nil for the
    /// legacy text-binding path handled by the caller.
    var textEditor: KeyboardTextEditing?

    /// Called for terminal cursor moves (touchpad).
    var onCursorMove: ((Int, Int) -> Void)?

    /// Called for toolbar actions (editor / terminal toolbars).
    var onToolbarAction: ((KeyboardToolbar.ToolbarAction) -> Void)?

    init(layer: KeyboardLayer = .letters) {
        self.layer = layer
    }

    // MARK: Key output

    /// Character a letter key inserts in the current Shift / caps state.
    func output(forLetter ch: Character) -> String {
        (isShift || isCapsLock) ? String(ch).uppercased() : String(ch).lowercased()
    }

    /// Inserts a character, then applies the post-press rules (one-shot
    /// Shift resets, variant popup closes).
    func insert(_ char: String) {
        if let editor = textEditor {
            editor.insertText(char)
        }
        if isShift && !isCapsLock {
            isShift = false
        }
        hideVariants()
    }

    func deleteBackward() {
        textEditor?.deleteBackward()
    }

    func moveCursor(deltaX: Int, deltaY: Int) {
        if textEditor != nil {
            textEditor?.moveCursor(deltaX: deltaX, deltaY: deltaY)
        } else {
            onCursorMove?(deltaX, deltaY)
        }
    }

    // MARK: Shift / caps lock

    /// Tap: shift on; tap again: caps lock; tap again: off.
    func toggleShift() {
        if isShift && !isCapsLock {
            isCapsLock = true
            isShift = false
        } else if isCapsLock {
            isCapsLock = false
        } else {
            isShift = true
        }
    }

    // MARK: Layer switching

    /// 123 / ABC key: toggles letters ↔ numbers, always back to the first
    /// symbol layer.
    func switchLayer() {
        switch layer {
        case .letters:
            layer = .numbers
            isSymbolLayer2 = false
        case .numbers:
            layer = .letters
            isSymbolLayer2 = false
        }
        hideVariants()
    }

    /// #+= key: toggles the second symbol layer.
    func toggleSymbolLayer2() {
        isSymbolLayer2.toggle()
    }

    /// Which symbol layer is currently visible.
    var visibleSymbolLayer: KeyboardSymbolLayer {
        isSymbolLayer2 ? .secondary : .primary
    }

    // MARK: Long-press variants

    private static let variantTable: [String: [String]] = [
        "a": ["á", "à", "â", "ä", "å"],
        "e": ["é", "è", "ê", "ë"],
        "i": ["í", "ì", "î", "ï"],
        "o": ["ó", "ò", "ô", "ö"],
        "u": ["ú", "ù", "û", "ü"],
        "n": ["ñ"],
        "c": ["ç"],
        "y": ["ý", "ÿ"],
        "-": ["–", "—"],
        "\"": ["\u{201C}", "\u{201D}", "\u{2018}", "\u{2019}"],
        "'": ["\u{2018}", "\u{2019}"],
        "#": ["§"],
    ]

    static func variants(for base: String) -> [String] {
        variantTable[base.lowercased()] ?? []
    }

    /// Shows the long-press variant popup for `base` (no-op when the key has
    /// no variants, e.g. most number-layer symbols).
    @discardableResult
    func showVariants(for base: String) -> Bool {
        let variants = Self.variants(for: base)
        guard !variants.isEmpty else { return false }
        variantChars = variants
        showVariantPopup = true
        return true
    }

    func hideVariants() {
        variantChars = []
        showVariantPopup = false
    }

    // MARK: Toolbar actions

    /// Terminal toolbar "…" menu actions.
    static let terminalMoreMenu: [KeyboardToolbar.ToolbarAction] = [.ctrlD, .ctrl]

    /// Editor toolbar "…" menu actions.
    static let editorMoreMenu: [KeyboardToolbar.ToolbarAction] = [.cut, .selectAll, .indent, .outdent]

    /// Routes a toolbar button press. `.more` only toggles the "…" menu and
    /// never reaches the callback; every other action is delivered.
    @discardableResult
    func handleToolbar(_ action: KeyboardToolbar.ToolbarAction) -> Bool {
        guard action != .more else { return false }
        hideVariants()
        onToolbarAction?(action)
        return true
    }
}

/// Which symbol layer the 123 key area is showing.
enum KeyboardSymbolLayer {
    case primary
    case secondary
}