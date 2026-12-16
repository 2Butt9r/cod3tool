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
    }
}

// MARK: - KeyboardView

/// A QWERTY keyboard view styled to look like the iOS keyboard.
/// Pure SwiftUI, iOS 17+.
public struct KeyboardView: View {
    @Binding var text: String
    @Binding var cursorPosition: Int
    let mode: KeyboardMode

    @State private var layer: KeyboardLayer
    @State private var isShift: Bool = false
    @State private var isCapsLock: Bool = false
    @State private var isSymbolLayer2: Bool = false
    @Environment(\.colorScheme) var colorScheme

    public init(
        text: Binding<String>,
        cursorPosition: Binding<Int>,
        mode: KeyboardMode = .editor,
        initialLayer: KeyboardLayer = .letters
    ) {
        _text = text
        _cursorPosition = cursorPosition
        self.mode = mode
        _layer = State(initialValue: initialLayer)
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
            VStack(spacing: m.gap) {
                mainKeyArea(m)
                bottomRow(m)
                toolbar(m)
            }
            .padding(m.margin)
        }
        .background(background)
    }

    // MARK: Main Key Area

    @ViewBuilder
    private func mainKeyArea(_ m: KeyboardMetrics) -> some View {
        switch layer {
        case .letters:
            letterRows(m)
        case .numbers:
            numberRows(m)
        case .symbols:
            if isSymbolLayer2 {
                symbolLayer2Rows(m)
            } else {
                symbolRows(m)
            }
        }
    }

    // MARK: Letter Rows

    private func letterRows(_ m: KeyboardMetrics) -> some View {
        VStack(spacing: m.gap) {
            // Row 1: Q W E R T Y U I O P
            HStack(spacing: m.gap) {
                ForEach("QWERTYUIOP", id: \.self) { ch in
                    letterKey(ch, m)
                }
            }
            // Row 2: A S D F G H J K L (indented, centered under row 1)
            HStack(spacing: m.gap) {
                Spacer().frame(width: m.row2Indent)
                ForEach("ASDFGHJKL", id: \.self) { ch in
                    letterKey(ch, m)
                }
                Spacer().frame(width: m.row2Indent)
            }
            // Row 3: Shift, Z X C V B N M, Delete
            HStack(spacing: m.gap) {
                shiftKey(m)
                ForEach("ZXCVBNM", id: \.self) { ch in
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
            // Row 1: 1 2 3 4 5 6 7 8 9 0
            HStack(spacing: m.gap) {
                ForEach("1234567890", id: \.self) { ch in
                    symbolKey(ch, m)
                }
            }
            // Row 2: - / : ; ( ) { } [ ]
            HStack(spacing: m.gap) {
                ForEach(["-", "/", ":", ";", "(", ")", "{", "}", "[", "]"], id: \.self) { ch in
                    symbolKey(ch, m)
                }
            }
            // Row 3: #+= . , = _ $ & @ " Delete
            HStack(spacing: m.gap) {
                symbolLayerToggleKey(m, width: 1.5 * unit)
                ForEach([".", ",", "=", "_", "$", "&", "@", "\""], id: \.self) { ch in
                    symbolKey(ch, m, width: unit)
                }
                deleteKey(m, width: 1.5 * unit)
            }
        }
    }

    // MARK: Symbol Rows (layer 1)

    private func symbolRows(_ m: KeyboardMetrics) -> some View {
        let unit = m.flankedUnit(8)
        return VStack(spacing: m.gap) {
            // Row 1: 1 2 3 4 5 6 7 8 9 0
            HStack(spacing: m.gap) {
                ForEach("1234567890", id: \.self) { ch in
                    symbolKey(ch, m)
                }
            }
            // Row 2: - / : ; ( ) { } [ ]
            HStack(spacing: m.gap) {
                ForEach(["-", "/", ":", ";", "(", ")", "{", "}", "[", "]"], id: \.self) { ch in
                    symbolKey(ch, m)
                }
            }
            // Row 3: #+= . , = _ $ & @ " Delete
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
                label: Text(layer == .letters ? "123" : "ABC")
                    .font(.system(size: m.bottomFontSize, weight: .medium))
                    .foregroundColor(keyTextColor),
                width: m.toggleKeyWidth,
                height: m.bottomKeyHeight,
                background: specialKeyBackground,
                pressed: specialKeyPressedBackground,
                m: m,
                action: switchLayer
            )

            // Space
            keyButton(
                label: Text("space")
                    .font(.system(size: m.bottomFontSize))
                    .foregroundColor(keyTextColor.opacity(0.5)),
                width: m.spaceKeyWidth,
                height: m.bottomKeyHeight,
                background: keyBackground,
                pressed: keyPressedBackground,
                m: m,
                action: insertSpace
            )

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

    private func toolbar(_ m: KeyboardMetrics) -> some View {
        HStack(spacing: m.gap) {
            switch mode {
            case .editor:
                toolbarButton(m, icon: "arrow.uturn.backward", action: {})
                toolbarButton(m, icon: "arrow.uturn.forward", action: {})
                toolbarButton(m, icon: "square.and.arrow.down", action: {})
                toolbarButton(m, icon: "doc.on.doc", action: {})
                toolbarButton(m, icon: "doc.on.clipboard", action: {})
                textToolbarButton(m, label: "Tab", action: {})
                toolbarButton(m, icon: "ellipsis", action: {})
            case .terminal:
                toolbarButton(m, icon: "arrow.up", action: {})
                toolbarButton(m, icon: "arrow.down", action: {})
                toolbarButton(m, icon: "arrow.left", action: {})
                toolbarButton(m, icon: "arrow.right", action: {})
                toolbarButton(m, icon: "doc.on.doc", action: {})
                toolbarButton(m, icon: "doc.on.clipboard", action: {})
                textToolbarButton(m, label: "Tab", action: {})
                textToolbarButton(m, label: "Esc", action: {})
                textToolbarButton(m, label: "Ctrl+C", action: {})
            }
            // Collapse stays pinned to the far right of the whole keyboard,
            // not just at the end of the option list.
            Spacer(minLength: m.gap)
            toolbarButton(m, icon: "chevron.down", action: {})
        }
    }

    // MARK: Key Builders

    /// Shared key builder: press feedback via `KeyStyle`, haptics on press.
    private func keyButton<Label: View>(
        label: Label,
        width: CGFloat,
        height: CGFloat,
        background: Color,
        pressed: Color,
        m: KeyboardMetrics,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: {
            KeyboardHaptics.keyPress()
            action()
        }) {
            label
                .frame(width: width, height: height)
        }
        .buttonStyle(KeyStyle(background: background, pressed: pressed, cornerRadius: m.cornerRadius))
    }

    private func letterKey(_ ch: Character, _ m: KeyboardMetrics) -> some View {
        let displayChar: String = isShift || isCapsLock
            ? String(ch).uppercased()
            : String(ch).lowercased()
        return keyButton(
            label: Text(displayChar)
                .font(.system(size: m.letterFontSize))
                .foregroundColor(keyTextColor),
            width: m.column,
            height: m.keyHeight,
            background: keyBackground,
            pressed: keyPressedBackground,
            m: m,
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
            action: { insertCharacter(ch) }
        )
    }

    private func shiftKey(_ m: KeyboardMetrics) -> some View {
        keyButton(
            label: Image(systemName: isCapsLock ? "shift.fill" : "shift")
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
            action: { isSymbolLayer2.toggle() }
        )
    }

    private func toolbarButton(_ m: KeyboardMetrics, icon: String, action: @escaping () -> Void) -> some View {
        keyButton(
            label: Image(systemName: icon)
                .font(.system(size: m.toolbarFontSize))
                .foregroundColor(keyTextColor),
            width: m.column * 0.9,
            height: m.toolbarKeyHeight,
            background: specialKeyBackground,
            pressed: specialKeyPressedBackground,
            m: m,
            action: action
        )
    }

    private func textToolbarButton(_ m: KeyboardMetrics, label: String, action: @escaping () -> Void) -> some View {
        keyButton(
            label: Text(label)
                .font(.system(size: m.toolbarFontSize, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundColor(keyTextColor),
            width: m.column * 1.1,
            height: m.toolbarKeyHeight,
            background: specialKeyBackground,
            pressed: specialKeyPressedBackground,
            m: m,
            action: action
        )
    }

    // MARK: Actions

    private func insertCharacter(_ char: String) {
        let prefix = String(text.prefix(cursorPosition))
        let suffix = String(text.dropFirst(cursorPosition))
        text = prefix + char + suffix
        cursorPosition += char.count
        if isShift && !isCapsLock {
            isShift = false
        }
    }

    private func insertSpace() {
        insertCharacter(" ")
    }

    private func insertNewline() {
        insertCharacter("\n")
    }

    private func deleteCharacter() {
        guard cursorPosition > 0 else { return }
        let prefix = String(text.prefix(cursorPosition - 1))
        let suffix = String(text.dropFirst(cursorPosition))
        text = prefix + suffix
        cursorPosition -= 1
    }

    private func toggleShift() {
        if isShift && !isCapsLock {
            // Double tap → caps lock
            isCapsLock = true
            isShift = false
        } else if isCapsLock {
            isCapsLock = false
        } else {
            isShift = true
        }
    }

    private func switchLayer() {
        switch layer {
        case .letters:
            layer = .numbers
            isSymbolLayer2 = false
        case .numbers, .symbols:
            layer = .letters
            isSymbolLayer2 = false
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
