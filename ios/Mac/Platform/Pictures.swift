import AppKit
import QuickLookUI
import SwiftUI

/// Photos and scans come to a Mac as files: it has no camera to hold over a document.
enum Capture: String, Identifiable {
    case photo, document
    var id: Self { self }

    static let hasCamera = false, hasScanner = false, isDenied = false
}

struct CaptureView: View {
    let capture: Capture
    let taken: (Data, _ type: String) -> Void

    var body: some View { EmptyView() }
}

/// QR codes are read from pictures and the clipboard: `ScannerView` offers both where there is no camera.
struct Scanner: View {
    static let isAvailable = false
    let read: (String) -> Void

    var body: some View { EmptyView() }
}

/// Several files on their way out of the vault.
struct ShareSheet: View {
    let files: [URL]

    var body: some View {
        VStack(spacing: 16) {
            Text(files.count, format: .number).font(.kwTitle)
            ShareLink(items: files) { Text("Share") }.buttonStyle(Pill(prominent: true, large: true))
        }
        .padding(32).background(Theme.panel)
    }
}

struct QuickLookView: NSViewRepresentable {
    let url: URL

    func makeNSView(context _: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal)!
        view.previewItem = url as NSURL
        return view
    }

    func updateNSView(_ view: QLPreviewView, context _: Context) {
        if (view.previewItem as? NSURL) as URL? != url { view.previewItem = url as NSURL }
    }
}

/// One photo at a time; the arrows turn them.
struct PhotoPages<Item: Identifiable, Page: View>: View where Item.ID == String {
    let photos: [Item]
    @Binding var current: String
    @ViewBuilder let page: (Item) -> Page

    var body: some View {
        ZStack { if let photo = photos.first(where: { $0.id == current }) { page(photo).id(photo.id) } }
            .focusable().focusEffectDisabled().onKeyPress(.leftArrow) { turn(-1) }.onKeyPress(.rightArrow) { turn(1) }
    }

    private func turn(_ by: Int) -> KeyPress.Result {
        guard let at = photos.firstIndex(where: { $0.id == current }), photos.indices.contains(at + by) else { return .ignored }
        current = photos[at + by].id
        return .handled
    }
}

struct ZoomImage: View {
    let image: NSImage
    let active: Bool
    let tapped: () -> Void
    @State private var scale = 1.0
    @GestureState private var pinch = 1.0

    var body: some View {
        Image(nsImage: image).resizable().scaledToFit().scaleEffect(scale * pinch).onTapGesture(perform: tapped)
            .gesture(MagnifyGesture().updating($pinch) { now, pinch, _ in pinch = now.magnification }.onEnded { scale = min(max(scale * $0.magnification, 1), 6) })
    }
}
