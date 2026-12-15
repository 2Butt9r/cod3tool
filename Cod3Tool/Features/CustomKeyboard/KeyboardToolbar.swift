import SwiftUI

/// Toolbar for the Cod3Tool custom keyboard, providing context-specific action buttons.
public struct KeyboardToolbar: View {
    let mode: KeyboardMode
    let onAction: (ToolbarAction) -> Void
    @Environment(\.colorScheme) var colorScheme

    public enum ToolbarAction: String, CaseIterable {
        case copy, paste, undo, redo, save, cut, selectAll, indent, outdent, tab
        case arrowUp, arrowDown, arrowLeft, arrowRight, esc, ctrlC, ctrlD, ctrl, dismiss, more
    }

    // MARK: - Layout data

    private var editorRows: [[ToolbarAction]] {
        [[.copy, .save, .paste],
         [.undo, .redo, .cut],
         [.selectAll, .indent, .outdent],
         [.tab, .more, .dismiss]]
    }

    private var terminalRows: [[ToolbarAction]] {
        [[.copy, .arrowUp, .paste],
         [.arrowLeft, .arrowDown, .arrowRight],
         [.esc, .ctrlC, .tab],
         [.ctrlD, .ctrl, .dismiss]]
    }

    private var rows: [[ToolbarAction]] {
        mode == .editor ? editorRows : terminalRows
    }

    // MARK: - View

    public var body: some View {
        VStack(spacing: 4) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 4) {
                    ForEach(row, id: \.self) { action in
                        toolbarButton(action)
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }

    // MARK: - Button

    @ViewBuilder
    private func toolbarButton(_ action: ToolbarAction) -> some View {
        Button {
            onAction(action)
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 6)
                    .fill(buttonBackground(action))
                    .frame(height: 36)

                buttonLabel(action)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(ToolbarButtonStyle(isDark: colorScheme == .dark))
    }

    @ViewBuilder
    private func buttonLabel(_ action: ToolbarAction) -> some View {
        switch action {
        case .copy:      Image(systemName: "doc.on.doc").font(.system(size: 12))
        case .paste:     Image(systemName: "doc.on.clipboard").font(.system(size: 12))
        case .undo:      Image(systemName: "arrow.uturn.backward").font(.system(size: 12))
        case .redo:      Image(systemName: "arrow.uturn.forward").font(.system(size: 12))
        case .save:      Image(systemName: "tray.and.arrow.down").font(.system(size: 12))
        case .cut:       Image(systemName: "scissors").font(.system(size: 12))
        case .selectAll: Image(systemName: "text.badge.checkmark").font(.system(size: 12))
        case .indent:    Image(systemName: "indent").font(.system(size: 12))
        case .outdent:   Image(systemName: "outdent").font(.system(size: 12))
        case .tab:       Text("Tab").font(.system(size: 10, weight: .medium))
        case .arrowUp:   Image(systemName: "arrow.up").font(.system(size: 12))
        case .arrowDown: Image(systemName: "arrow.down").font(.system(size: 12))
        case .arrowLeft: Image(systemName: "arrow.left").font(.system(size: 12))
        case .arrowRight:Image(systemName: "arrow.right").font(.system(size: 12))
        case .esc:       Text("Esc").font(.system(size: 10, weight: .medium))
        case .ctrlC:     Text("Ctrl+C").font(.system(size: 10, weight: .medium))
        case .ctrlD:     Text("Ctrl+D").font(.system(size: 10, weight: .medium))
        case .ctrl:      Text("Ctrl").font(.system(size: 10, weight: .medium))
        case .dismiss:   Image(systemName: "chevron.down").font(.system(size: 14, weight: .semibold))
        case .more:      Text("...").font(.system(size: 12, weight: .medium))
        }
    }

    private func buttonBackground(_ action: ToolbarAction) -> Color {
        if action == .dismiss {
            return colorScheme == .dark
                ? Color(red: 0.35, green: 0.35, blue: 0.40)
                : Color(red: 0.80, green: 0.80, blue: 0.85)
        }
        return colorScheme == .dark
            ? Color(red: 0.22, green: 0.22, blue: 0.25)
            : Color(red: 0.90, green: 0.90, blue: 0.92)
    }
}

// MARK: - Button style

private struct ToolbarButtonStyle: ButtonStyle {
    let isDark: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}
