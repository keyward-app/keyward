import AVFoundation
import PDFKit
import SwiftUI
import VisionKit

enum Capture: String, Identifiable {
    case photo, document
    var id: Self { self }

    static var hasCamera: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }
    static var hasScanner: Bool { VNDocumentCameraViewController.isSupported }
    static var isDenied: Bool { [.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .video)) }
}

/// The system's sheet for sending several files.
struct ShareSheet: UIViewControllerRepresentable {
    let files: [URL]
    func makeUIViewController(context _: Context) -> UIActivityViewController { UIActivityViewController(activityItems: files, applicationActivities: nil) }
    func updateUIViewController(_: UIActivityViewController, context _: Context) {}
}

/// A photo of the camera, or the pages of a document as one PDF. Goes straight to the vault, never to the photo library.
struct CaptureView: UIViewControllerRepresentable {
    let capture: Capture
    let taken: (Data, _ type: String) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UIViewController {
        switch capture {
        case .photo:
            let camera = UIImagePickerController()
            camera.sourceType = .camera
            camera.delegate = context.coordinator
            return camera
        case .document:
            let scanner = VNDocumentCameraViewController()
            scanner.delegate = context.coordinator
            return scanner
        }
    }

    func updateUIViewController(_: UIViewController, context: Context) {}

    @MainActor final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate, @preconcurrency VNDocumentCameraViewControllerDelegate {
        private let view: CaptureView
        init(_ view: CaptureView) { self.view = view }

        func imagePickerController(_: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let data = (info[.originalImage] as? UIImage)?.jpegData(compressionQuality: 0.85) { view.taken(data, "jpg") }
            view.dismiss()
        }

        func imagePickerControllerDidCancel(_: UIImagePickerController) { view.dismiss() }

        func documentCameraViewController(_: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            let file = PDFDocument()
            for i in 0..<scan.pageCount {
                if let page = PDFPage(image: scan.imageOfPage(at: i), options: [.compressionQuality: 0.7]) { file.insert(page, at: file.pageCount) }
            }
            if file.pageCount > 0, let data = file.dataRepresentation() { view.taken(data, "pdf") }
            view.dismiss()
        }

        func documentCameraViewControllerDidCancel(_: VNDocumentCameraViewController) { view.dismiss() }
        func documentCameraViewController(_: VNDocumentCameraViewController, didFailWithError _: any Error) { view.dismiss() }
    }
}
