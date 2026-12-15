// QRCodeScanner.swift
// A thin SwiftUI wrapper around VisionKit's `DataScannerViewController` that
// scans a single QR code and hands the decoded string to `onScan`.
//
// Used by the pairing screen (todo: iPhone 配對流程 2/3) to read the
// `cod3tool://pair?code=...&host=...` QR the desktop agent displays.

import SwiftUI
import VisionKit

struct QRCodeScanner: UIViewRepresentable {
    /// Called on the main thread with the first decoded QR string.
    var onScan: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onScan: onScan)
    }

    func makeUIView(context: Context) -> DataScannerViewController {
        let controller = DataScannerViewController()
        controller.delegate = context.coordinator
        controller.dataScannerSession = DataScannerSession()
        controller.scanFor = .code
        controller.supportedSchemas = [QRCodeRecognition()]
        controller.showsFrame = true
        controller.startScanning()
        return controller
    }

    func updateUIView(_ uiView: DataScannerViewController, context: Context) {}

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        private let onScan: (String) -> Void
        private var handled = false

        init(onScan: @escaping (String) -> Void) {
            self.onScan = onScan
        }

        func dataScannerViewController(
            _ controller: DataScannerViewController,
            didScanData data: [DataScannerResult]
        ) {
            guard !handled,
                  let item = data.first?.item,
                  let payload = item.string,
                  !payload.isEmpty
            else { return }
            handled = true
            controller.stopScanning()
            DispatchQueue.main.async { [onScan] in
                onScan(payload)
            }
        }
    }
}