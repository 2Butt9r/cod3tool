//
//  KeyboardInsetMonitor.swift
//  Cod3Tool
//
//  Shared observer that publishes the current keyboard inset (the full
//  keyboard height, including the custom toolbar row) so content areas
//  (editor, terminal) can keep the active line visible above the keyboard.
//

import SwiftUI
import UIKit

/// Publishes the keyboard bottom inset driven by the system keyboard
/// notifications.
///
/// - `inset` is the full keyboard height (the keyboard frame already
///   includes the custom toolbar, because `KeyboardInputView` reports the
///   total height via `UIInputView.inputViewHeight`) while the keyboard is
///   visible, and `0` while it is hidden.
/// - Updates are animated with the keyboard's own duration/curve, so any
///   SwiftUI layout that consumes `inset` tracks the keyboard animation.
public final class KeyboardInsetMonitor: ObservableObject {
    public static let shared = KeyboardInsetMonitor()

    /// Bottom inset to reserve above content: keyboard height incl. toolbar.
    @Published public private(set) var inset: CGFloat = 0
    /// `true` while the keyboard is on screen.
    @Published public private(set) var isVisible: Bool = false

    private init() {
        let center = NotificationCenter.default
        center.addObserver(
            self,
            selector: #selector(keyboardWillChangeFrame(_:)),
            name: UIResponder.keyboardWillChangeFrameNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(keyboardWillHide(_:)),
            name: UIResponder.keyboardWillHideNotification,
            object: nil
        )
    }

    @objc private func keyboardWillChangeFrame(_ note: Notification) {
        guard
            let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
            frame.height > 0
        else { return }
        let duration = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? CGFloat) ?? 0.25
        withAnimation(.easeInOut(duration: max(duration, 0.01))) {
            inset = frame.height
            isVisible = true
        }
    }

    @objc private func keyboardWillHide(_ note: Notification) {
        let duration = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? CGFloat) ?? 0.25
        withAnimation(.easeInOut(duration: max(duration, 0.01))) {
            inset = 0
            isVisible = false
        }
    }
}
