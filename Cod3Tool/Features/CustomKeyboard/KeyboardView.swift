import SwiftUI

// MARK: - Enums

/// The mode the keyboard is used in, affecting the toolbar content.
public enum KeyboardMode: String {
    case editor
    case terminal
}

private enum KeyboardLayer {
    case letters
    case numbers
    case symbols
}

// MARK: - KeyboardView

/// A QWERTY keyboard view styled to look like the iOS keyboard.
/// Pure SwiftUI, iOS 17+. Spike 6 prototype.
public struct KeyboardView: View {
    @Binding var text: String
    @Binding var cursorPosition: Int
    let mode: KeyboardMode

    @State private var layer: KeyboardLayer = .letters
    @State private var isShift: Bool = false
    @State private var isCapsLock: Bool = false
    @State private var isSymbolLayer2: Bool = false
    @Environment(\.colorScheme) var colorScheme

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
        VStack(spacing: 0) {
            mainKeyArea
            bottomRow
            toolbar
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 8)
        .background(background)
    }

    // MARK: Main Key Area

    @ViewBuilder
    private var mainKeyArea: some View {
        switch layer {
        case .letters:
            letterRows
        case .numbers:
            numberRows
        case .symbols:
            if isSymbolLayer2 {
                symbolLayer2Rows
            } else {
                symbolRows
            }
        }
    }

    // MARK: Letter Rows

    private var letterRows: some View {
        VStack(spacing: 2) {
            // Row 1: Q W E R T Y U I O P
            HStack(spacing: 2) {
                ForEach("QWERTYUIOP", id: \.self) { ch in
                    letterKey(ch)
                }
            }
            // Row 2: A S D F G H J K L (indented)
            HStack(spacing: 2) {
                Spacer().frame(width: 20)
                ForEach("ASDFGHJKL", id: \.self) { ch in
                    letterKey(ch)
                }
                Spacer().frame(width: 20)
            }
            // Row 3: Shift, Z X C V B N M, Delete
            HStack(spacing: 2) {
                shiftKey
                ForEach("ZXCVBNM", id: \.self) { ch in
                    letterKey(ch)
                }
                deleteKey
            }
        }
    }

    // MARK: Number Rows

    private var numberRows: some View {
        VStack(spacing: 2) {
            // Row 1: 1 2 3 4 5 6 7 8 9 0
            HStack(spacing: 2) {
                ForEach("1234567890", id: \.self) { ch in
                    symbolKey(ch, fontSize: 18)
                }
            }
            // Row 2: - / : ; ( ) { } [ ]
            HStack(spacing: 2) {
                ForEach(["-", "/", ":", ";", "(", ")", "{", "}", "[", "]"], id: \.self) { ch in
                    symbolKey(ch, fontSize: 16)
                }
            }
            // Row 3: #+= . , = _ $ & @ " Delete
            HStack(spacing: 2) {
                symbolLayerToggleKey
                ForEach([".", ",", "=", "_", "$", "&", "@", "\""], id: \.self) { ch in
                    symbolKey(ch, fontSize: 16)
                }
                deleteKey
            }
        }
    }

    // MARK: Symbol Rows (layer 1)

    private var symbolRows: some View {
        VStack(spacing: 2) {
            // Row 1: 1 2 3 4 5 6 7 8 9 0
            HStack(spacing: 2) {
                ForEach("1234567890", id: \.self) { ch in
                    symbolKey(ch, fontSize: 18)
                }
            }
            // Row 2: - / : ; ( ) { } [ ]
            HStack(spacing: 2) {
                ForEach(["-", "/", ":", ";", "(", ")", "{", "}", "[", "]"], id: \.self) { ch in
                    symbolKey(ch, fontSize: 16)
                }
            }
            // Row 3: #+= . , = _ $ & @ " Delete
            HStack(spacing: 2) {
                symbolLayerToggleKey
                ForEach([".", ",", "=", "_", "$", "&", "@", "\""], id: \.self) { ch in
                    symbolKey(ch, fontSize: 16)
                }
                deleteKey
            }
        }
    }

    // MARK: Symbol Layer 2 Rows (#+=)

    private var symbolLayer2Rows: some View {
        VStack(spacing: 2) {
            // Row 1: ? ! ' % ^ ~ ` | \
            HStack(spacing: 2) {
                ForEach(["?", "!", "'", "%", "^", "~", "`", "|", "\\"], id: \.self) { ch in
                    symbolKey(ch, fontSize: 16)
                }
            }
            // Row 2: # + = < > * / & $
            HStack(spacing: 2) {
                ForEach(["#", "+", "=", "<", ">", "*", "/", "&", "$"], id: \.self) { ch in
                    symbolKey(ch, fontSize: 16)
                }
            }
            // Row 3: remaining symbols
            HStack(spacing: 2) {
                symbolLayerToggleKey
                ForEach(["[", "]", "{", "}", "(", ")", ";", ":", ","], id: \.self) { ch in
                    symbolKey(ch, fontSize: 16)
                }
                deleteKey
            }
        }
    }

    // MARK: Bottom Row

    private var bottomRow: some View {
        HStack(spacing: 2) {
            // 123 / ABC toggle
            Button(action: switchLayer) {
                Text(layer == .letters ? "123" : "ABC")
                    .font(.system(size: 16, weight: .medium))
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(specialKeyBackground)
                    .foregroundColor(keyTextColor)
                    .cornerRadius(5)
            }
            .buttonStyle(.plain)
            .frame(width: 70)

            // Space
            Button(action: insertSpace) {
                Text("space")
                    .font(.system(size: 16))
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(keyBackground)
                    .foregroundColor(keyTextColor.opacity(0.5))
                    .cornerRadius(5)
            }
            .buttonStyle(.plain)

            // Return
            Button(action: insertNewline) {
                Text("return")
                    .font(.system(size: 16, weight: .medium))
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(returnKeyBackground)
                    .foregroundColor(.white)
                    .cornerRadius(5)
            }
            .buttonStyle(.plain)
            .frame(width: 100)
        }
        .padding(.top, 2)
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: 8) {
            switch mode {
            case .editor:
                toolbarButton(icon: "arrow.uturn.backward", action: {})
                toolbarButton(icon: "arrow.uturn.forward", action: {})
                toolbarButton(icon: "square.and.arrow.down", action: {})
                toolbarButton(icon: "doc.on.doc", action: {})
                toolbarButton(icon: "doc.on.clipboard", action: {})
                Text("Tab")
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 36, height: 30)
                    .background(specialKeyBackground)
                    .foregroundColor(keyTextColor)
                    .cornerRadius(4)
                toolbarButton(icon: "ellipsis", action: {})
            case .terminal:
                toolbarButton(icon: "arrow.up", action: {})
                toolbarButton(icon: "arrow.down", action: {})
                toolbarButton(icon: "arrow.left", action: {})
                toolbarButton(icon: "arrow.right", action: {})
                toolbarButton(icon: "doc.on.doc", action: {})
                toolbarButton(icon: "doc.on.clipboard", action: {})
                Text("Tab")
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 36, height: 30)
                    .background(specialKeyBackground)
                    .foregroundColor(keyTextColor)
                    .cornerRadius(4)
                Text("Esc")
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 36, height: 30)
                    .background(specialKeyBackground)
                    .foregroundColor(keyTextColor)
                    .cornerRadius(4)
                Text("Ctrl+C")
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 50, height: 30)
                    .background(specialKeyBackground)
                    .foregroundColor(keyTextColor)
                    .cornerRadius(4)
            }
            Spacer()
            // Collapse button always at the far right
            toolbarButton(icon: "chevron.down", action: {})
        }
        .padding(.top, 6)
        .padding(.horizontal, 4)
    }

    // MARK: Key Builders

    private func letterKey(_ ch: Character) -> some View {
        let displayChar: String = isShift || isCapsLock
            ? String(ch).uppercased()
            : String(ch).lowercased()

        return Button(action: { insertCharacter(displayChar) }) {
            Text(displayChar)
                .font(.system(size: 18))
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(keyBackground)
                .foregroundColor(keyTextColor)
                .cornerRadius(5)
        }
        .buttonStyle(.plain)
    }

    private func symbolKey(_ ch: String, fontSize: CGFloat) -> some View {
        Button(action: { insertCharacter(ch) }) {
            Text(ch)
                .font(.system(size: fontSize))
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(keyBackground)
                .foregroundColor(keyTextColor)
                .cornerRadius(5)
        }
        .buttonStyle(.plain)
    }

    private var shiftKey: some View {
        Button(action: toggleShift) {
            Image(systemName: isCapsLock ? "shift.fill" : "shift")
                .font(.system(size: 18))
                .frame(width: 50)
                .frame(height: 44)
                .background(specialKeyBackground)
                .foregroundColor(keyTextColor)
                .cornerRadius(5)
        }
        .buttonStyle(.plain)
    }

    private var deleteKey: some View {
        Button(action: deleteCharacter) {
            Image(systemName: "delete.left")
                .font(.system(size: 18))
                .frame(width: 50)
                .frame(height: 44)
                .background(specialKeyBackground)
                .foregroundColor(keyTextColor)
                .cornerRadius(5)
        }
        .buttonStyle(.plain)
    }

    private var symbolLayerToggleKey: some View {
        Button(action: { isSymbolLayer2.toggle() }) {
            Text("#+=")
                .font(.system(size: 14, weight: .medium))
                .frame(width: 50)
                .frame(height: 44)
                .background(specialKeyBackground)
                .foregroundColor(keyTextColor)
                .cornerRadius(5)
        }
        .buttonStyle(.plain)
    }

    private func toolbarButton(icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 16))
                .frame(width: 36, height: 30)
                .background(specialKeyBackground)
                .foregroundColor(keyTextColor)
                .cornerRadius(4)
        }
        .buttonStyle(.plain)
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

#Preview {
    @Previewable @State var text = "Hello"
    @Previewable @State var cursor = 5
    return KeyboardView(text: $text, cursorPosition: $cursor, mode: .editor)
        .frame(height: 260)
}
