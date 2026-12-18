// QRCodeScanner.swift
// A thin SwiftUI wrapper around VisionKit's `DataScannerViewController` that
// scans a single QR code and hands the decoded string to `onScan`.
//
// Used by the pairing screen (todo: iPhone 配對流程 2/3) to read the
// `cod3tool://pair?code=...&host=...` QR the desktop agent displays.

import SwiftUI
import VisionKit

struct QRCodeScanner: UIViewControllerRepresentable {
    /// Called on the main thread with the first decoded QR string.
    var onScan: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onScan: onScan)
    }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let controller = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            recognizesMultipleItems: false,
            isHighlightingEnabled: true)
        controller.delegate = context.coordinator
        // iOS 17: startScanning() is async throws; kick it off on the main actor.
        Task { @MainActor in
            try? await controller.startScanning()
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: DataScannerViewController, context: Context) {}

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        private let onScan: (String) -> Void
        private var handled = false

        init(onScan: @escaping (String) -> Void) {
            self.onScan = onScan
        }

        func dataScanner(
            _ dataScanner: DataScannerViewController,
            didAdd addedItems: [DataScanner.Item],
            allItems: [DataScanner.Item]
        ) {
            guard !handled else { return }
            for item in addedItems {
                if case .barcode(let barcode) = item,
                   let payload = barcode.payloadStringValue,
                   !payload.isEmpty {
                    handled = true
                    dataScanner.stopScanning()
                    DispatchQueue.main.async { [onScan] in
                        onScan(payload)
                    }
                    return
                }
            }
        }
    }
}