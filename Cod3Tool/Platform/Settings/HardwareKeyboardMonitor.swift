import Foundation
import UIKit

/// Tracks whether a hardware (external) keyboard is currently connected.
///
/// While a hardware keyboard is connected the custom keyboard (attached via
/// `inputView`) should be hidden so physical keys reach the focused view
/// (UITextView / SwiftTerm TerminalView) directly.
public final class HardwareKeyboardMonitor: ObservableObject {
    public static let shared = HardwareKeyboardMonitor()

    /// `true` while at least one hardware keyboard is connected.
    @Published public private(set) var isHardwareKeyboardConnected = false

    private var observers: [NSObjectProtocol] = []

    public init() {
        refresh()
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(
            forName: UIApplication.keyboardWillConnectNotification,
            object: nil, queue: .main
        ) { [weak self] _ in self?.refresh() })
        observers.append(nc.addObserver(
            forName: UIApplication.keyboardWillDisconnectNotification,
            object: nil, queue: .main
        ) { [weak self] _ in self?.refresh() })
    }

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    private func refresh() {
        let connected = UIApplication.shared
            .connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .contains { $0.hasKeyboard }
        if connected != isHardwareKeyboardConnected {
            isHardwareKeyboardConnected = connected
        }
    }
}
