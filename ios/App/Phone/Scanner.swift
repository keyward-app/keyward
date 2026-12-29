import SwiftUI
import VisionKit

/// The camera, looking for QR codes.
struct Scanner: UIViewControllerRepresentable {
    static var isAvailable: Bool { DataScannerViewController.isSupported && DataScannerViewController.isAvailable }

    let read: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        try? scanner.startScanning()
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) { context.coordinator.read = read }
    func makeCoordinator() -> Coordinator { Coordinator(read) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var read: (String) -> Void
        init(_ read: @escaping (String) -> Void) { self.read = read }

        func dataScanner(_ scanner: DataScannerViewController, didAdd added: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let code) in added { if let text = code.payloadStringValue { read(text); return } }
        }
    }
}
