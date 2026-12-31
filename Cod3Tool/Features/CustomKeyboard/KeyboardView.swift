import SwiftUI

// MARK: - Enums

/// The mode the keyboard is used in, affecting the toolbar content.
public enum KeyboardMode: String {
    case editor
    case terminal
}

/// The layer the keyboard starts on (used by previews and tests).
public enum KeyboardLayer: Hashable {
    case letters
    case numbers
}

// MARK: - Metrics

/// Proportional keyboard metrics, derived from the available width.
///
/// No point values are hard-coded: every size is a fraction of the keyboard
/// width, following the layout structure of the iOS default keyboard
/// (10 equal columns, centered 9-key second row, 1.5-column shift/delete,
/// 1.75 / 5.5 / 2.75-column bottom row, small uniform gaps).
struct KeyboardMetrics {
    let width: CGFloat

    /// Side/top/bottom margin of the keyboard body.
    var margin: CGFloat { width * 0.01 }

    /// Uniform gap between keys.
    var gap: CGFloat { width * 0.005 }

    /// Inner width (excluding margins).
    var innerWidth: CGFloat { width - 2 * margin }

    /// One column of the 10-column grid.
    var column: CGFloat { (innerWidth - 9 * gap) / 10 }

    /// Key height for the top three rows.
    var keyHeight: CGFloat { column * 0.82 }

    /// Bottom row (space bar row) is taller than the letter rows.
    var bottomKeyHeight: CGFloat { keyHeight * 1.4 }

    /// Toolbar row height.
    var toolbarKeyHeight: CGFloat { keyHeight * 0.75 }

    /// Key corner radius (small, like the iOS keys).
    var cornerRadius: CGFloat { column * 0.12 }

    /// Second-row indent: centers 9 keys under 10.
    var row2Indent: CGFloat { (column + gap) / 2 }

    /// Width of a key spanning `n` columns (fractional allowed).
    func span(_ n: CGFloat) -> CGFloat { n * column + (n - 1) * gap }

    /// Column width for rows that hold 9 keys (e.g. the #+= second layer).
    var symbolWideColumn: CGFloat { (innerWidth - 8 * gap) / 9 }

    /// Unit width for a row holding `n` middle keys flanked by two 1.5-unit
    /// special keys (#+= / delete on the 123 layer).
    func flankedUnit(_ n: Int) -> CGFloat {
        (innerWidth - CGFloat(n + 1) * gap) / (CGFloat(n) + 3)
    }

    // Bottom row: 123 / space / Return, fractions of the usable width.
    var toggleKeyWidth: CGFloat { (innerWidth - 2 * gap) * 0.175 }
    var spaceKeyWidth: CGFloat { (innerWidth - 2 * gap) * 0.55 }
    var returnKeyWidth: CGFloat { (innerWidth - 2 * gap) * 0.275 }

    // Fonts scale with the keys.
    var letterFontSize: CGFloat { column * 0.5 }
    var symbolFontSize: CGFloat { column * 0.45 }
    var bottomFontSize: CGFloat { column * 0.42 }
    var toolbarFontSize: CGFloat { column * 0.38 }
}

// MARK: - Press feedback

/// Visual press feedback: the key darkens and dips slightly while pressed,
/// like the iOS system keyboard.
struct KeyStyle: ButtonStyle {
    var background: Color
    var pressed: Color
    var cornerRadius: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? pressed : background)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.06), value: configuration.isPressed)
            // Haptic on touch-DOWN (visual feedback is already on the same
            // frame); no release haptic, so one tap is not two haptics.
            .onChange(of: configuration.isPressed) { isPressed in
                if isPressed {
                    KeyboardHaptics.keyPress()
                }
            }
    }
}

// MARK: - KeyboardView

/// A QWERTY keyboard view styled to look like the iOS keyboard.
/// Pure SwiftUI, iOS 17+.
public struct KeyboardView: View {
    @Binding var text: String
    @Binding var cursorPosition: Int
    let mode: KeyboardMode

    /// All keyboard state + key/toolbar logic lives in `KeyboardSession`
    /// (pure, unit-testable); this view only renders it.
    @StateObject private var session: KeyboardSession
    @State private var spacePressed: Bool = false
    @State private var spacePressTime: Date?
    @State private var touchpadLastLocation: CGPoint = .zero
    @State private var touchpadAccumX: CGFloat = 0
    @State private var touchpadAccumY: CGFloat = 0
    @Environment(\.colorScheme) var colorScheme

    /// Direct editor target (UITextView / terminal adapter). When set, key
    /// events go straight to the editor (insertText / deleteBackward) with no
    /// binding round-trip, so a keypress never triggers a full-file recompute.
    /// When nil, the legacy `text` / `cursorPosition` binding path is used.
    var textEditor: KeyboardTextEditing? = nil

    public init(
        text: Binding<String>,
        cursorPosition: Binding<Int>,
        mode: KeyboardMode = .editor,
        initialLayer: KeyboardLayer = .letters,
        onCursorMove: ((_ deltaX: Int, _ deltaY: Int) -> Void)? = nil,
        onToolbarAction: ((KeyboardToolbar.ToolbarAction) -> Void)? = nil,
        textEditor: KeyboardTextEditing? = nil
    ) {
        _text = text
        _cursorPosition = cursorPosition
        self.mode = mode
        self.textEditor = textEditor
        _session = StateObject(wrappedValue: KeyboardSession(layer: initialLayer))
        session.textEditor = textEditor
        session.onCursorMove = onCursorMove
        session.onToolbarAction = onToolbarAction
        KeyboardHaptics.prepare()
    }

    // MARK: Colors

    private var keyBackground: Color {
        colorScheme == .dark ? Color(red: 44/255, green: 44/255, blue: 46/255) : .white
    }

    private var keyPressedBackground: Color {
        colorScheme == .dark ? Color(red: 60/255, green: 60/255, blue: 62/255) : Color(white: 0.85)
    }

    private var specialKeyBackground: Color {
        colorScheme == .dark ? Color(red: 92/255, green: 92/255, blue: 92/255) : Color(red: 209/255, green: 209/255, blue: 214/255)
    }

    private var specialKeyPressedBackground: Color {
        colorScheme == .dark ? Color(red: 110/255, green: 110/255, blue: 110/255) : Color(red: 180/255, green: 180/255, blue: 185/255)
    }

    private var returnKeyBackground: Color {
        Color(red: 0/255, green: 122/255, blue: 255/255)
    }

    private var returnKeyPressedBackground: Color {
        Color(red: 0/255, green: 100/255, blue: 220/255)
    }

    private var keyTextColor: Color {
        colorScheme == .dark ? .white : .black
    }

    private var background: Color {
        colorScheme == .dark ? .black : Color(red: 0.93, green: 0.93, blue: 0.95)
    }

    // MARK: Body

    public var body: some View {
        GeometryReader { geo in
            let m = KeyboardMetrics(width: geo.size.width)
            let isLandscape = geo.size.width > geo.size.height
            // Both editor and terminal use a full-width top toolbar row in
            // landscape (dismiss pinned to the far right); no right-side grid.
            let rightWidth: CGFloat = 0
            let leftWidth = isLandscape
                ? geo.size.width - 2 * m.margin - rightWidth - m.gap
                : geo.size.width
            let lm = KeyboardMetrics(width: leftWidth)
            ZStack(alignment: .top) {
                if isLandscape {
                    // Landscape: bottom row keeps 123 / space / Return.
                    // Editor and terminal: full-width top toolbar row,
                    // dismiss pinned to the far right edge of the keyboard.
                    VStack(spacing: m.gap) {
                        if mode == .editor {
                            editorToolbar(lm)
                        } else {
                            terminalToolbarRow(lm)
                        }
                        HStack(alignment: .top, spacing: m.gap) {
                            if session.isTouchpadMode {
                                VStack(spacing: lm.gap) {
                                    touchpadSurface(lm)
                                    bottomRow(lm)
                                }
                            } else {
                                VStack(spacing: lm.gap) {
                                    mainKeyArea(lm)
                                    bottomRow(lm)
                                }
                            }
                        }
                    }
                    .padding(m.margin)
                } else {
                    // Portrait: toolbar takes the candidate-row slot on top
                    // (replaces it, no extra row added), no toolbar at bottom.
                    VStack(spacing: m.gap) {
                        if mode == .editor {
                            editorToolbar(m)
                        } else {
                            terminalToolbarRow(m)
                        }
                        if session.isTouchpadMode {
                            touchpadSurface(m)
                        } else {
                            mainKeyArea(m)
                        }
                        bottomRow(m)
                    }
                    .padding(m.margin)
                }
                if session.showVariantPopup && !session.isTouchpadMode {
                    variantPopup(m)
                        .padding(.horizontal, m.margin)
                        .padding(.top, m.margin)
                }
            }
        }
        .background(background)
        .animation(.easeInOut(duration: 0.15), value: session.isTouchpadMode)
    }

    // MARK: Main Key Area

    @ViewBuilder
    private func mainKeyArea(_ m: KeyboardMetrics) -> some View {
        switch session.layer {
        case .letters:
            letterRows(m)
        case .numbers:
            if session.isSymbolLayer2 {
                symbolLayer2Rows(m)
            } else {
                numberRows(m)
            }
        }
    }

    // MARK: Letter Rows

    private func letterRows(_ m: KeyboardMetrics) -> some View {
        VStack(spacing: m.gap) {
            // Row 1: Q W E R T Y U I O P
            HStack(spacing: m.gap) {
                ForEach(Array("QWERTYUIOP").map(String.init), id: \.self) { ch in
                    letterKey(ch, m)
                }
            }
            // Row 2: A S D F G H J K L (indented, centered under row 1)
            HStack(spacing: m.gap) {
                Spacer().frame(width: m.row2Indent)
                ForEach(Array("ASDFGHJKL").map(String.init), id: \.self) { ch in
                    letterKey(ch, m)
                }
                Spacer().frame(width: m.row2Indent)
            }
            // Row 3: Shift, Z X C V B N M, Delete
            HStack(spacing: m.gap) {
                shiftKey(m)
                ForEach(Array("ZXCVBNM").map(String.init), id: \.self) { ch in
                    letterKey(ch, m)
                }
                deleteKey(m)
            }
        }
    }

    // MARK: Number Rows

    private func numberRows(_ m: KeyboardMetrics) -> some View {
        let unit = m.flankedUnit(8)
        return VStack(spacing: m.gap) {
            // Row 1: 1 2 3 4 5 6 7 8 9 0 (full width)
            HStack(spacing: m.gap) {
                ForEach(Array("1234567890").map(String.init), id: \.self) { ch in
                    symbolKey(ch, m)
                }
            }
            // Row 2: - / : ; ( ) { } [ ] — 9 keys centered (staggered, iOS style)
            HStack(spacing: m.gap) {
                Spacer().frame(width: m.row2Indent)
                ForEach(["-", "/", ":", ";", "(", ")", "{", "}", "[", "]"], id: \.self) { ch in
                    symbolKey(ch, m)
                }
                Spacer().frame(width: m.row2Indent)
            }
            // Row 3: #+= . , = _ $ & @ " delete
            HStack(spacing: m.gap) {
                symbolLayerToggleKey(m, width: 1.5 * unit)
                ForEach([".", ",", "=", "_", "$", "&", "@", "\""], id: \.self) { ch in
                    symbolKey(ch, m, width: unit)
                }
                deleteKey(m, width: 1.5 * unit)
            }
        }
    }

    // MARK: Symbol Layer 2 Rows (#+=)

    private func symbolLayer2Rows(_ m: KeyboardMetrics) -> some View {
        let unit = m.flankedUnit(9)
        return VStack(spacing: m.gap) {
            // Row 1: ? ! ' % ^ ~ ` | \
            HStack(spacing: m.gap) {
                ForEach(["?", "!", "'", "%", "^", "~", "`", "|", "\\"], id: \.self) { ch in
                    symbolKey(ch, m, width: m.symbolWideColumn)
                }
            }
            // Row 2: # + = < > * / & $
            HStack(spacing: m.gap) {
                ForEach(["#", "+", "=", "<", ">", "*", "/", "&", "$"], id: \.self) { ch in
                    symbolKey(ch, m, width: m.symbolWideColumn)
                }
            }
            // Row 3: remaining symbols
            HStack(spacing: m.gap) {
                symbolLayerToggleKey(m, width: 1.5 * unit)
                ForEach(["[", "]", "{", "}", "(", ")", ";", ":", ","], id: \.self) { ch in
                    symbolKey(ch, m, width: unit)
                }
                deleteKey(m, width: 1.5 * unit)
            }
        }
    }

    // MARK: Bottom Row

    private func bottomRow(_ m: KeyboardMetrics) -> some View {
        HStack(spacing: m.gap) {
            // 123 / ABC toggle
            keyButton(
                label: Text(session.layer == .letters ? "123" : "ABC")
                    .font(.system(size: m.bottomFontSize, weight: .medium))
                    .foregroundColor(keyTextColor),
                width: m.toggleKeyWidth,
                height: m.bottomKeyHeight,
                background: specialKeyBackground,
                pressed: specialKeyPressedBackground,
                m: m,
                action: switchLayer
            )

            // Space (long-press → touchpad cursor mode)
            spaceKey(m)

            // Return
            keyButton(
                label: Text("return")
                    .font(.system(size: m.bottomFontSize, weight: .medium))
                    .foregroundColor(.white),
                width: m.returnKeyWidth,
                height: m.bottomKeyHeight,
                background: returnKeyBackground,
                pressed: returnKeyPressedBackground,
                m: m,
                action: insertNewline
            )
        }
    }

    // MARK: Toolbar

    /// Editor toolbar (both orientations): fixed order 復原、重做、儲存、複製、
    /// 貼上、Tab、收起 — icon buttons, Tab as the word "Tab", cut / select-all /
    /// indent / outdent inside the "…" menu. Dismiss is pinned to the far
    /// right edge of the whole keyboard, on the top layer, never scrolled away.
    private func editorToolbar(_ m: KeyboardMetrics) -> some View {
        EditorToolbar(onAction: { action in
            session.handleToolbar(action)
        }, keyHeight: m.toolbarKeyHeight)
    }

    /// Terminal toolbar (both orientations): fixed order 方向鍵（↑ ↓ ← → 一橫排）、
    /// 複製、貼上、Tab、Esc、`Ctrl+C`、收起 — icons, Tab/Esc/`Ctrl+C` as text,
    /// `Ctrl+D` / Ctrl inside the "…" menu. Dismiss is pinned to the far
    /// right edge of the whole keyboard, on the top layer, never scrolled away.
    private func terminalToolbarRow(_ m: KeyboardMetrics) -> some View {
        TerminalToolbar(onAction: { action in
            session.handleToolbar(action)
        }, keyHeight: m.toolbarKeyHeight)
    }

    // MARK: Key Builders

    /// Shared key builder: press feedback via `KeyStyle` (haptic fires on
    /// touch-down inside `KeyStyle`), so the action stays a plain, fast call.
    private func keyButton<Label: View>(
        label: Label,
        width: CGFloat,
        height: CGFloat,
        background: Color,
        pressed: Color,
        m: KeyboardMetrics,
        longPressAction: (() -> Void)? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: {
            action()
        }) {
            label
                .frame(width: width, height: height)
        }
        .buttonStyle(KeyStyle(background: background, pressed: pressed, cornerRadius: m.cornerRadius))
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.4).onEnded { _ in
                longPressAction?()
            }
        )
    }

    private func letterKey(_ ch: Character, _ m: KeyboardMetrics) -> some View {
        let displayChar = session.output(forLetter: ch)
        return keyButton(
            label: Text(displayChar)
                .font(.system(size: m.letterFontSize))
                .foregroundColor(keyTextColor),
            width: m.column,
            height: m.keyHeight,
            background: keyBackground,
            pressed: keyPressedBackground,
            m: m,
            longPressAction: { showVariants(for: String(ch)) },
            action: { insertCharacter(displayChar) }
        )
    }

    private func symbolKey(_ ch: String, _ m: KeyboardMetrics, width: CGFloat? = nil) -> some View {
        keyButton(
            label: Text(ch)
                .font(.system(size: m.symbolFontSize))
                .foregroundColor(keyTextColor),
            width: width ?? m.column,
            height: m.keyHeight,
            background: keyBackground,
            pressed: keyPressedBackground,
            m: m,
            longPressAction: { showVariants(for: ch) },
            action: { insertCharacter(ch) }
        )
    }

    // MARK: Variant Popup (long-press)

    private func variantPopup(_ m: KeyboardMetrics) -> some View {
        HStack(spacing: m.gap) {
            ForEach(session.variantChars, id: \.self) { ch in
                keyButton(
                    label: Text(ch)
                        .font(.system(size: m.letterFontSize))
                        .foregroundColor(keyTextColor),
                    width: m.column,
                    height: m.keyHeight * 0.85,
                    background: specialKeyBackground,
                    pressed: specialKeyPressedBackground,
                    m: m,
                    action: { insertCharacter(ch) }
                )
            }
        }
    }

    private func shiftKey(_ m: KeyboardMetrics) -> some View {
        keyButton(
            label: Image(systemName: session.isCapsLock ? "shift.fill" : "shift")
                .font(.system(size: m.symbolFontSize))
                .foregroundColor(keyTextColor),
            width: m.span(1.5),
            height: m.keyHeight,
            background: specialKeyBackground,
            pressed: specialKeyPressedBackground,
            m: m,
            action: toggleShift
        )
    }

    private func deleteKey(_ m: KeyboardMetrics, width: CGFloat? = nil) -> some View {
        keyButton(
            label: Image(systemName: "delete.left")
                .font(.system(size: m.symbolFontSize))
                .foregroundColor(keyTextColor),
            width: width ?? m.span(1.5),
            height: m.keyHeight,
            background: specialKeyBackground,
            pressed: specialKeyPressedBackground,
            m: m,
            action: deleteCharacter
        )
    }

    private func symbolLayerToggleKey(_ m: KeyboardMetrics, width: CGFloat? = nil) -> some View {
        keyButton(
            label: Text("#+=")
                .font(.system(size: m.symbolFontSize, weight: .medium))
                .foregroundColor(keyTextColor),
            width: width ?? m.span(1.5),
            height: m.keyHeight,
            background: specialKeyBackground,
            pressed: specialKeyPressedBackground,
            m: m,
            action: { session.toggleSymbolLayer2() }
        )
    }

    // MARK: Actions (logic in KeyboardSession; view only bridges the
    // legacy text-binding path)

    private func insertCharacter(_ char: String) {
        if textEditor == nil {
            let prefix = String(text.prefix(cursorPosition))
            let suffix = String(text.dropFirst(cursorPosition))
            text = prefix + char + suffix
            cursorPosition += char.count
        }
        session.insert(char)
    }

    private func insertSpace() {
        insertCharacter(" ")
    }

    private func insertNewline() {
        insertCharacter("\n")
    }

    private func deleteCharacter() {
        if textEditor == nil {
            guard cursorPosition > 0 else { return }
            let prefix = String(text.prefix(cursorPosition - 1))
            let suffix = String(text.dropFirst(cursorPosition))
            text = prefix + suffix
            cursorPosition -= 1
        } else {
            session.deleteBackward()
        }
    }

    private func showVariants(for base: String) {
        session.showVariants(for: base)
    }

    private func toggleShift() {
        session.toggleShift()
    }

    private func switchLayer() {
        session.switchLayer()
    }
    // MARK: Touchpad (spacebar long-press cursor mode)

    /// Spacebar key that enters touchpad cursor mode on long-press (> 0.4 s).
    /// Visual press feedback and haptic fire on touch-DOWN (same frame, well
    /// within 16 ms); no release haptic.
    private func spaceKey(_ m: KeyboardMetrics) -> some View {
        RoundedRectangle(cornerRadius: m.cornerRadius, style: .continuous)
            .fill(spacePressed ? keyPressedBackground : keyBackground)
            .frame(width: m.spaceKeyWidth, height: m.bottomKeyHeight)
            .overlay(
                Text("space")
                    .font(.system(size: m.bottomFontSize))
                    .foregroundColor(keyTextColor.opacity(0.5))
            )
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let now = Date()
                        if spacePressTime == nil {
                            spacePressTime = now
                            spacePressed = true
                            KeyboardHaptics.keyPress()
                            touchpadLastLocation = value.location
                            touchpadAccumX = 0
                            touchpadAccumY = 0
                        }
                        let duration = now.timeIntervalSince(spacePressTime!)
                        if duration > 0.4 && !session.isTouchpadMode {
                            session.isTouchpadMode = true
                        }
                        if session.isTouchpadMode {
                            let dx = value.location.x - touchpadLastLocation.x
                            let dy = value.location.y - touchpadLastLocation.y
                            touchpadLastLocation = value.location
                            touchpadAccumX += dx
                            touchpadAccumY += dy
                            applyTouchpadDelta()
                        }
                    }
                    .onEnded { _ in
                        let duration = spacePressTime.map { Date().timeIntervalSince($0) } ?? 0
                        spacePressTime = nil
                        spacePressed = false
                        if duration <= 0.4 {
                            insertSpace()
                        }
                        session.isTouchpadMode = false
                        touchpadAccumX = 0
                        touchpadAccumY = 0
                    }
            )
    }

    /// Flat touchpad surface shown while in touchpad mode (replaces the
    /// main key area; bottom row and toolbar stay in place).
    private func touchpadSurface(_ m: KeyboardMetrics) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: m.cornerRadius, style: .continuous)
                .fill(keyBackground)
            VStack(spacing: 4) {
                Image(systemName: "cursorarrow.rays")
                    .font(.system(size: m.column * 0.7))
                    .foregroundColor(keyTextColor.opacity(0.3))
                Text("slide to move cursor")
                    .font(.system(size: m.toolbarFontSize))
                    .foregroundColor(keyTextColor.opacity(0.4))
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: m.keyHeight * 3 + m.gap * 2)
    }

    /// Converts accumulated touchpad drag into cursor deltas and applies them.
    private func applyTouchpadDelta() {
        let stepX: CGFloat = 8
        let stepY: CGFloat = 12

        var deltaX = 0
        while abs(touchpadAccumX) >= stepX {
            deltaX += touchpadAccumX > 0 ? 1 : -1
            touchpadAccumX -= touchpadAccumX > 0 ? stepX : -stepX
        }

        var deltaY = 0
        while abs(touchpadAccumY) >= stepY {
            deltaY += touchpadAccumY > 0 ? 1 : -1
            touchpadAccumY -= touchpadAccumY > 0 ? stepY : -stepY
        }

        if deltaX != 0 || deltaY != 0 {
            moveCursor(deltaX: deltaX, deltaY: deltaY)
        }
    }

    /// Moves the cursor by the given delta.
    /// Editor: direct editor target (selectedRange), or `cursorPosition` fallback.
    /// Terminal: forwards to `onCursorMove` for escape-sequence handling.
    private func moveCursor(deltaX: Int, deltaY: Int) {
        if textEditor == nil && mode == .editor {
            let newPos = cursorPosition + deltaX
            cursorPosition = max(0, min(newPos, text.count))
        } else {
            session.moveCursor(deltaX: deltaX, deltaY: deltaY)
        }
    }
}

// MARK: - Preview

#Preview("ABC") {
    @Previewable @State var text = "Hello"
    @Previewable @State var cursor = 5
    return KeyboardView(text: $text, cursorPosition: $cursor, mode: .editor, initialLayer: .letters)
        .frame(height: 280)
}

#Preview("123") {
    @Previewable @State var text = "Hello"
    @Previewable @State var cursor = 5
    return KeyboardView(text: $text, cursorPosition: $cursor, mode: .editor, initialLayer: .numbers)
        .frame(height: 280)
}
