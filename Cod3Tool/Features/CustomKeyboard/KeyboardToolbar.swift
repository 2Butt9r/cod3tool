import SwiftUI

/// Toolbar for the Cod3Tool custom keyboard, providing context-specific action buttons.
public struct KeyboardToolbar: View {
    let mode: KeyboardMode
    let onAction: (ToolbarAction) -> Void
    /// Height of each grid key (fills the right-side column in landscape).
    var keyHeight: CGFloat = 36
    @Environment(\.colorScheme) var colorScheme

    public enum ToolbarAction: String, CaseIterable {
        case copy, paste, undo, redo, save, cut, selectAll, indent, outdent, tab
        case arrowUp, arrowDown, arrowLeft, arrowRight, esc, ctrlC, ctrlD, ctrl, dismiss, more
    }

    // MARK: - Layout data

    private var terminalRows: [[ToolbarAction]] {
        [[.copy, .arrowUp, .paste],
         [.arrowLeft, .arrowDown, .arrowRight],
         [.esc, .ctrlC, .ctrlD],
         [.tab, .ctrl, .dismiss]]
    }

    private var rows: [[ToolbarAction]] {
        terminalRows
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
                    .frame(height: keyHeight)

                buttonLabel(action)
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(ToolbarButtonStyle(isDark: colorScheme == .dark))
        .accessibilityLabel(action.accessibilityName)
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

// MARK: - Editor toolbar (fixed 7-button row)

/// Editor toolbar, per the decided spec:
/// 復原、重做、儲存、複製、貼上、Tab、收起 — 7 buttons, fixed order.
/// Buttons are icon-based; Tab is shown as the word "Tab" (no symbol).
/// 剪下 / 全選 / 縮排 / 取消縮排 are tucked into the "…" menu.
/// Dismiss (收起) is pinned to the far right edge of the whole keyboard
/// and rendered outside the horizontally scrollable row, so it stays on
/// the top layer and is never scrolled away — always visible.
public struct EditorToolbar: View {
    let onAction: (KeyboardToolbar.ToolbarAction) -> Void
    /// Height of each button.
    var keyHeight: CGFloat = 30
    @Environment(\.colorScheme) var colorScheme
    @State private var showMoreMenu: Bool = false

    /// Fixed order per the decided spec (dismiss is pinned separately).
    private let row: [KeyboardToolbar.ToolbarAction] = [
        .undo, .redo, .save, .copy, .paste, .tab, .more
    ]
    /// Actions tucked into the "…" menu.
    private let moreMenu: [KeyboardToolbar.ToolbarAction] = [
        .cut, .selectAll, .indent, .outdent
    ]

    private var dismissWidth: CGFloat { keyHeight * 1.1 }

    public var body: some View {
        ZStack(alignment: .topTrailing) {
            HStack(spacing: 6) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(row, id: \.self) { action in
                            button(action)
                        }
                        // Keep the scrollable content from sliding under
                        // the pinned dismiss button.
                        Color.clear.frame(width: dismissWidth + 6)
                    }
                }
                // Dismiss: far right of the whole keyboard, top layer,
                // never scrolled away by the row above.
                button(.dismiss)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)

            if showMoreMenu {
                moreMenuRow
                    .offset(y: -(keyHeight + 26))
            }
        }
    }

    private var moreMenuRow: some View {
        HStack(spacing: 6) {
            ForEach(moreMenu, id: \.self) { action in
                button(action)
            }
        }
        .padding(6)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(colorScheme == .dark
                    ? Color(red: 0.15, green: 0.15, blue: 0.17)
                    : Color.white)
                .shadow(radius: 4)
        )
        .padding(.trailing, 8)
    }

    private func button(_ action: KeyboardToolbar.ToolbarAction) -> some View {
        Button {
            if action == .more {
                showMoreMenu.toggle()
            } else {
                showMoreMenu = false
                onAction(action)
            }
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 6)
                    .fill(buttonBackground(action))
                    .frame(width: action == .dismiss ? dismissWidth : keyHeight * 0.95)
                    .frame(height: keyHeight)

                buttonLabel(action)
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(ToolbarButtonStyle(isDark: colorScheme == .dark))
        .accessibilityLabel(action.accessibilityName)
    }

    @ViewBuilder
    private func buttonLabel(_ action: KeyboardToolbar.ToolbarAction) -> some View {
        switch action {
        case .undo:      Image(systemName: "arrow.uturn.backward").font(.system(size: 12))
        case .redo:      Image(systemName: "arrow.uturn.forward").font(.system(size: 12))
        case .save:      Image(systemName: "tray.and.arrow.down").font(.system(size: 12))
        case .copy:      Image(systemName: "doc.on.doc").font(.system(size: 12))
        case .paste:     Image(systemName: "doc.on.clipboard").font(.system(size: 12))
        case .tab:       Text("Tab").font(.system(size: 10, weight: .medium))
        case .more:      Text("...").font(.system(size: 12, weight: .medium))
        case .dismiss:   Image(systemName: "chevron.down").font(.system(size: 14, weight: .semibold))
        case .cut:       Image(systemName: "scissors").font(.system(size: 12))
        case .selectAll: Image(systemName: "text.badge.checkmark").font(.system(size: 12))
        case .indent:    Image(systemName: "indent").font(.system(size: 12))
        case .outdent:   Image(systemName: "outdent").font(.system(size: 12))
        default:         EmptyView()
        }
    }

    private func buttonBackground(_ action: KeyboardToolbar.ToolbarAction) -> Color {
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

// MARK: - Terminal toolbar (fixed single row)

/// Terminal toolbar, per the decided spec:
/// 方向鍵、複製、貼上、Tab、Esc、`Ctrl+C`、收起 — fixed order.
/// Arrows are one horizontal row left-to-right: ↑ ↓ ← → (no inverted-T).
/// Buttons are icon-based, except Tab shown as the word "Tab" and
/// Esc / `Ctrl+C` shown as text. `Ctrl+D` / Ctrl are tucked into "...".
/// Dismiss (收起) is pinned to the far right edge of the whole keyboard
/// and rendered outside the horizontally scrollable row, so it stays on
/// the top layer and is never scrolled away — always visible.
public struct TerminalToolbar: View {
    let onAction: (KeyboardToolbar.ToolbarAction) -> Void
    /// Height of each button.
    var keyHeight: CGFloat = 30
    @Environment(\.colorScheme) var colorScheme
    @State private var showMoreMenu: Bool = false

    /// Fixed order per the decided spec (dismiss is pinned separately).
    private let row: [KeyboardToolbar.ToolbarAction] = [
        .arrowUp, .arrowDown, .arrowLeft, .arrowRight,
        .copy, .paste, .tab, .esc, .ctrlC, .more
    ]
    /// Actions tucked into the "…" menu.
    private let moreMenu: [KeyboardToolbar.ToolbarAction] = [
        .ctrlD, .ctrl
    ]

    private var dismissWidth: CGFloat { keyHeight * 1.1 }

    public var body: some View {
        ZStack(alignment: .topTrailing) {
            HStack(spacing: 6) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(row, id: \.self) { action in
                            button(action)
                        }
                        // Keep the scrollable content from sliding under
                        // the pinned dismiss button.
                        Color.clear.frame(width: dismissWidth + 6)
                    }
                }
                // Dismiss: far right of the whole keyboard, top layer,
                // never scrolled away by the row above.
                button(.dismiss)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)

            if showMoreMenu {
                moreMenuRow
                    .offset(y: -(keyHeight + 26))
            }
        }
    }

    private var moreMenuRow: some View {
        HStack(spacing: 6) {
            ForEach(moreMenu, id: \.self) { action in
                button(action)
            }
        }
        .padding(6)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(colorScheme == .dark
                    ? Color(red: 0.15, green: 0.15, blue: 0.17)
                    : Color.white)
                .shadow(radius: 4)
        )
        .padding(.trailing, 8)
    }

    private func button(_ action: KeyboardToolbar.ToolbarAction) -> some View {
        Button {
            if action == .more {
                showMoreMenu.toggle()
            } else {
                showMoreMenu = false
                onAction(action)
            }
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 6)
                    .fill(buttonBackground(action))
                    .frame(width: action == .dismiss ? dismissWidth : keyHeight * 0.95)
                    .frame(height: keyHeight)

                buttonLabel(action)
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(ToolbarButtonStyle(isDark: colorScheme == .dark))
        .accessibilityLabel(action.accessibilityName)
    }

    @ViewBuilder
    private func buttonLabel(_ action: KeyboardToolbar.ToolbarAction) -> some View {
        switch action {
        case .arrowUp:    Image(systemName: "arrow.up").font(.system(size: 12))
        case .arrowDown:  Image(systemName: "arrow.down").font(.system(size: 12))
        case .arrowLeft:  Image(systemName: "arrow.left").font(.system(size: 12))
        case .arrowRight: Image(systemName: "arrow.right").font(.system(size: 12))
        case .copy:       Image(systemName: "doc.on.doc").font(.system(size: 12))
        case .paste:      Image(systemName: "doc.on.clipboard").font(.system(size: 12))
        case .tab:        Text("Tab").font(.system(size: 10, weight: .medium))
        case .esc:        Text("Esc").font(.system(size: 10, weight: .medium))
        case .ctrlC:      Text("Ctrl+C").font(.system(size: 10, weight: .medium))
        case .more:       Text("...").font(.system(size: 12, weight: .medium))
        case .dismiss:    Image(systemName: "chevron.down").font(.system(size: 14, weight: .semibold))
        case .ctrlD:      Text("Ctrl+D").font(.system(size: 10, weight: .medium))
        case .ctrl:       Text("Ctrl").font(.system(size: 10, weight: .medium))
        default:          EmptyView()
        }
    }

    private func buttonBackground(_ action: KeyboardToolbar.ToolbarAction) -> Color {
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

// MARK: - Landscape right-side cluster (Phase 8)

/// Landscape function cluster: 3 columns x 4 rows on the right of the main
/// keys, no toolbar row above and no strip below (rules.md keyboard spec).
/// Terminal: 複製↑貼上 / ←↓→ / Esc Ctrl+C Ctrl+D / Tab Ctrl 收起.
/// Editor:   複製儲存貼上 / 復原重做剪下 / 全選縮排取消縮排 / Tab ... 收起.
public struct LandscapeKeyboardCluster: View {
    let mode: KeyboardMode
    let onAction: (KeyboardToolbar.ToolbarAction) -> Void
    var keyHeight: CGFloat = 36
    @Environment(\.colorScheme) var colorScheme

    private var rows: [[KeyboardToolbar.ToolbarAction]] {
        switch mode {
        case .terminal:
            return [[.copy, .arrowUp, .paste],
                    [.arrowLeft, .arrowDown, .arrowRight],
                    [.esc, .ctrlC, .ctrlD],
                    [.tab, .ctrl, .dismiss]]
        case .editor:
            return [[.copy, .save, .paste],
                    [.undo, .redo, .cut],
                    [.selectAll, .indent, .outdent],
                    [.tab, .more, .dismiss]]
        }
    }

    public var body: some View {
        VStack(spacing: 4) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 4) {
                    ForEach(row, id: \.self) { action in
                        if action == .more {
                            // Editor 橫式功能區「...」溢出（照規格）：
                            // 剪下 / 全選 / 縮排（+ 取消縮排，與直式一致）。
                            Menu {
                                Button { onAction(.cut) } label: {
                                    Label("剪下", systemImage: "scissors")
                                }
                                Button { onAction(.selectAll) } label: {
                                    Label("全選", systemImage: "text.badge.checkmark")
                                }
                                Button { onAction(.indent) } label: {
                                    Label("縮排", systemImage: "indent")
                                }
                                Button { onAction(.outdent) } label: {
                                    Label("取消縮排", systemImage: "outdent")
                                }
                            } label: {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(buttonBackground(action))
                                        .frame(height: keyHeight)
                                    buttonLabel(action)
                                }
                                .contentShape(Rectangle())
                            }
                            .accessibilityLabel("更多動作")
                            .accessibilityHint("剪下、全選、縮排、取消縮排")
                        } else {
                            Button {
                                onAction(action)
                            } label: {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(buttonBackground(action))
                                        .frame(height: keyHeight)
                                    buttonLabel(action)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(ToolbarButtonStyle(isDark: colorScheme == .dark))
                            .accessibilityLabel(accessibilityName(action))
                        }
                    }
                }
            }
        }
    }

    private func accessibilityName(_ action: KeyboardToolbar.ToolbarAction) -> String {
        switch action {
        case .copy: return "複製"
        case .paste: return "貼上"
        case .undo: return "復原"
        case .redo: return "重做"
        case .save: return "儲存"
        case .cut: return "剪下"
        case .selectAll: return "全選"
        case .indent: return "縮排"
        case .outdent: return "取消縮排"
        case .tab: return "Tab"
        case .arrowUp: return "上"
        case .arrowDown: return "下"
        case .arrowLeft: return "左"
        case .arrowRight: return "右"
        case .esc: return "Esc"
        case .ctrlC: return "Ctrl+C"
        case .ctrlD: return "Ctrl+D"
        case .ctrl: return "Ctrl"
        case .dismiss: return "收起鍵盤"
        case .more: return "更多"
        }
    }

    @ViewBuilder
    private func buttonLabel(_ action: KeyboardToolbar.ToolbarAction) -> some View {
        switch action {
        case .copy: Image(systemName: "doc.on.doc").font(.system(size: 12))
        case .paste: Image(systemName: "doc.on.clipboard").font(.system(size: 12))
        case .undo: Image(systemName: "arrow.uturn.backward").font(.system(size: 12))
        case .redo: Image(systemName: "arrow.uturn.forward").font(.system(size: 12))
        case .save: Image(systemName: "tray.and.arrow.down").font(.system(size: 12))
        case .cut: Image(systemName: "scissors").font(.system(size: 12))
        case .selectAll: Image(systemName: "text.badge.checkmark").font(.system(size: 12))
        case .indent: Image(systemName: "indent").font(.system(size: 12))
        case .outdent: Image(systemName: "outdent").font(.system(size: 12))
        case .tab: Text("Tab").font(.system(size: 10, weight: .medium))
        case .arrowUp: Image(systemName: "arrow.up").font(.system(size: 12))
        case .arrowDown: Image(systemName: "arrow.down").font(.system(size: 12))
        case .arrowLeft: Image(systemName: "arrow.left").font(.system(size: 12))
        case .arrowRight: Image(systemName: "arrow.right").font(.system(size: 12))
        case .esc: Text("Esc").font(.system(size: 10, weight: .medium))
        case .ctrlC: Text("Ctrl+C").font(.system(size: 9, weight: .medium))
        case .ctrlD: Text("Ctrl+D").font(.system(size: 9, weight: .medium))
        case .ctrl: Text("Ctrl").font(.system(size: 10, weight: .medium))
        case .dismiss: Image(systemName: "chevron.down").font(.system(size: 14, weight: .semibold))
        case .more: Text("...").font(.system(size: 12, weight: .medium))
        }
    }

    private func buttonBackground(_ action: KeyboardToolbar.ToolbarAction) -> Color {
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

// MARK: - Accessibility names (146 無障礙全面檢查)

extension KeyboardToolbar.ToolbarAction {
    var accessibilityName: String {
        switch self {
        case .copy: return "複製"
        case .paste: return "貼上"
        case .undo: return "復原"
        case .redo: return "重做"
        case .save: return "儲存"
        case .cut: return "剪下"
        case .selectAll: return "全選"
        case .indent: return "縮排"
        case .outdent: return "取消縮排"
        case .tab: return "Tab"
        case .arrowUp: return "上"
        case .arrowDown: return "下"
        case .arrowLeft: return "左"
        case .arrowRight: return "右"
        case .esc: return "Esc"
        case .ctrlC: return "Ctrl+C"
        case .ctrlD: return "Ctrl+D"
        case .ctrl: return "Ctrl"
        case .dismiss: return "收起鍵盤"
        case .more: return "更多動作"
        }
    }
}
