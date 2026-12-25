import KeywardKit
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Attachments card shown on the item screen

struct AttachmentsCard: View {
    let item: Item
    /// Asks for the master password first when the item wants it.
    let allow: (@escaping () -> Void) -> Void
    @Environment(AppModel.self) private var model
    @State private var downloading: String?        // attachment id being downloaded
    @State private var failure: Failure?
    @State private var viewer: AttachmentViewer?

    var body: some View {
        VStack(spacing: 10) {
            Card {
                ForEach(item.attachments) { attachment in
                    AttachmentRow(
                        attachment: attachment,
                        busy: downloading == attachment.id
                    ) { allow { open(attachment) } }
                }
            }
            FailureCard(failure: failure)
        }
        .sheet(item: $viewer) { v in
            AttachmentViewerSheet(viewer: v)
                .onDisappear { AttachmentTempStore.shared.delete(v.url) }
        }
        .onChange(of: model.phase) { _, phase in
            if phase != .unlocked { viewer = nil }
        }
    }

    private func open(_ attachment: Attachment) {
        guard downloading == nil else { return }
        downloading = attachment.id
        failure = nil
        Task {
            defer { downloading = nil }
            do {
                guard let vault = model.vault else { return }
                let data = try await vault.downloadAttachment(attachment, cipherID: item.id)
                let url = try AttachmentTempStore.shared.write(data, suggestedName: attachment.fileName)
                viewer = AttachmentViewer(url: url, fileName: attachment.fileName, size: attachment.size, data: data)
            } catch is CancellationError {
            } catch {
                failure = describeAttachmentError(error)
            }
        }
    }
}

struct AttachmentRow: View {
    let attachment: Attachment
    let busy: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: fileIcon(attachment.fileName))
                    .font(.title3).foregroundStyle(Theme.accent)
                    .frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: attachment.fileName)
                        .font(.body).lineLimit(2).multilineTextAlignment(.leading)
                    Text(attachment.size, format: .byteCount(style: .file))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if busy {
                    ProgressView().tint(Theme.accent)
                } else {
                    Image(systemName: "arrow.down.circle")
                        .foregroundStyle(.secondary)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(Press()).foregroundStyle(.primary)
        .disabled(busy)
        .accessibilityLabel(Text("Download \(attachment.fileName)"))
    }
}

// MARK: - Viewer dispatch

struct AttachmentViewer: Identifiable {
    let id = UUID()
    let url: URL
    let fileName: String
    let size: Int64
    let data: Data
}

struct AttachmentViewerSheet: View {
    let viewer: AttachmentViewer
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    @Environment(\.isSceneCaptured) private var captured

    var body: some View {
        NavigationStack {
            Group {
                if captured { ContentUnavailableView("Hidden while the screen is recorded", systemImage: "eye.slash") }
                else {
                    Unseen(touchable: true, fills: true) {
                        if isZip { zipView } else if isTextLike || isTextSourceForced { textView } else { quickLookOrFallback }
                    }
                }
            }
            .navigationTitle(viewer.fileName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    ShareLink(item: viewer.url) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel(Text("Share"))
                }
            }
        }
        .onChange(of: model.phase) { _, phase in
            if phase != .unlocked { dismiss() }
        }
    }

    private var ext: String { (viewer.fileName as NSString).pathExtension.lowercased() }

    private var isZip: Bool { ext == "zip" }

    // HTML and SVG: show as source text to prevent script/remote-resource execution.
    private var isTextSourceForced: Bool { ["html", "htm", "svg"].contains(ext) }

    private var isTextLike: Bool {
        guard !isZip, !isQuickLookKnown else { return false }
        return looksLikeText(viewer.data)
    }

    private var isQuickLookKnown: Bool {
        let knownExts: Set<String> = ["pdf", "png", "jpg", "jpeg", "gif", "bmp", "tiff", "heic", "heif",
                                      "webp", "txt", "rtf", "csv", "doc", "docx", "xls", "xlsx",
                                      "ppt", "pptx", "numbers", "pages", "mp3", "mp4", "mov",
                                      "m4a", "m4v", "aiff", "wav"]
        return knownExts.contains(ext)
    }

    @ViewBuilder private var zipView: some View {
        ZipContentsView(data: viewer.data, fileName: viewer.fileName)
    }

    @ViewBuilder private var textView: some View {
        TextFileView(data: viewer.data)
    }

    @ViewBuilder private var quickLookOrFallback: some View {
        // A private key is text and never gets here: this one is Keynote.
        if isQuickLookKnown || ext == "key" {
            QuickLookView(url: viewer.url)
        } else {
            NoPreviewView(fileName: viewer.fileName, size: viewer.size, url: viewer.url)
        }
    }
}

// MARK: - QuickLook bridge

struct QuickLookView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> QLPreviewController {
        let vc = QLPreviewController()
        vc.dataSource = context.coordinator
        return vc
    }

    func updateUIViewController(_ vc: QLPreviewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem { url as NSURL }
    }
}

// MARK: - Text viewer

struct TextFileView: View {
    static let limit = 200_000
    let data: Data

    private var text: String {
        // One Text cannot lay out megabytes; the whole file is there to share.
        if data.count > Self.limit { return String(decoding: data.prefix(Self.limit), as: UTF8.self) + "\n…" }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) ?? ""
    }

    var body: some View {
        ScrollView {
            Text(verbatim: text)
                .font(.body.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
        }
        .background { Backdrop() }
    }
}

// MARK: - ZIP viewer

struct ZipContentsView: View {
    let data: Data
    let fileName: String
    @State private var entries: [ZipEntry] = []
    @State private var failure: Failure?
    @State private var extracting: Int?
    @State private var extractedViewer: AttachmentViewer?

    var body: some View {
        List {
            if failure != nil { FailureCard(failure: failure).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
            ForEach(entries) { entry in
                ZipEntryRow(entry: entry, busy: extracting == entry.id) { openEntry(entry) }
            }
        }
        .page()
        .sheet(item: $extractedViewer) { v in
            AttachmentViewerSheet(viewer: v)
                .onDisappear { AttachmentTempStore.shared.delete(v.url) }
        }
        .onAppear { loadEntries() }
        .animation(.easeOut(duration: 0.2), value: entries.count)
    }

    private func loadEntries() {
        do { entries = try ZipReader(data: data).entries() } catch { failure = describeAttachmentError(error) }
    }

    private func openEntry(_ entry: ZipEntry) {
        guard !entry.isDirectory, extracting == nil else { return }
        extracting = entry.id
        failure = nil
        Task {
            defer { extracting = nil }
            do {
                let archive = data
                let entryData = try await Task.detached { try ZipReader(data: archive).extract(entry) }.value
                let name = (entry.path as NSString).lastPathComponent
                let url = try AttachmentTempStore.shared.write(entryData, suggestedName: name)
                extractedViewer = AttachmentViewer(url: url, fileName: name, size: Int64(entryData.count), data: entryData)
            } catch {
                failure = describeAttachmentError(error)
            }
        }
    }
}

struct ZipEntryRow: View {
    let entry: ZipEntry
    let busy: Bool
    let action: () -> Void

    var body: some View {
        if entry.isDirectory {
            Label {
                Text(verbatim: entry.path).font(.footnote).foregroundStyle(.secondary)
            } icon: { Image(systemName: "folder").foregroundStyle(.secondary) }
        } else {
            Button(action: action) {
                HStack(spacing: 10) {
                    Image(systemName: fileIcon(entry.path))
                        .foregroundStyle(Theme.accent).frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: entry.path).lineLimit(2)
                        Text(Int64(entry.uncompressedSize), format: .byteCount(style: .file))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if entry.isEncrypted {
                        Image(systemName: "lock").foregroundStyle(.secondary)
                    } else if busy {
                        ProgressView()
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain).disabled(busy || entry.isEncrypted)
            .accessibilityLabel(Text(verbatim: entry.path))
        }
    }
}

// MARK: - No-preview fallback

struct NoPreviewView: View {
    let fileName: String
    let size: Int64
    let url: URL

    private var ext: String {
        let e = (fileName as NSString).pathExtension
        return e.isEmpty ? String(spoken: "Unknown") : e.uppercased()
    }

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "doc.questionmark").font(.system(size: 64)).foregroundStyle(.secondary)
            VStack(spacing: 6) {
                Text(verbatim: fileName).font(.headline).multilineTextAlignment(.center)
                Text(verbatim: "\(ext) · \(size.formatted(.byteCount(style: .file)))")
                    .font(.subheadline).foregroundStyle(.secondary)
                Text("No preview available for this file type.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            ShareLink(item: url) {
                Label("Share", systemImage: "square.and.arrow.up")
                    .font(.body.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 38)
            }
            .glassButton().padding(.horizontal, 32)
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { Backdrop() }
    }
}

// MARK: - Helpers

private func looksLikeText(_ data: Data) -> Bool {
    guard !data.isEmpty else { return true }
    // Check for NUL bytes and high-control-characters in the first 8 KB.
    let sample = data.prefix(8192)
    if sample.contains(0) { return false }
    guard let _ = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) else { return false }
    return true
}

func fileIcon(_ name: String) -> String {
    let ext = (name as NSString).pathExtension.lowercased()
    switch ext {
    case "pdf": return "doc.richtext"
    case "png", "jpg", "jpeg", "gif", "bmp", "tiff", "heic", "heif", "webp", "svg":
        return "photo"
    case "txt", "md", "log", "env", "pem", "key", "conf", "yml", "yaml", "json", "ovpn":
        return "doc.plaintext"
    case "zip": return "archivebox"
    case "mp3", "m4a", "aiff", "wav": return "music.note"
    case "mp4", "mov", "m4v": return "play.rectangle"
    case "doc", "docx", "rtf": return "doc.text"
    case "xls", "xlsx", "csv": return "tablecells"
    case "ppt", "pptx": return "rectangle.on.rectangle"
    default: return "doc"
    }
}

private func describeAttachmentError(_ error: Error) -> Failure {
    let text = switch error {
    case AttachmentError.tooLarge: String(spoken: "The file is larger than 100 MB, too large to open on the phone.")
    case AttachmentError.badFormat, CryptoError.macMismatch, ZipError.crcMismatch, ZipError.truncated, ZipError.notAZip:
        String(spoken: "The file is damaged or was changed on the way.")
    case AttachmentError.badUrl: String(spoken: "The server did not say where the file is.")
    case ZipError.encrypted: String(spoken: "This file is locked with a password of its own.")
    case ZipError.zip64NotSupported, ZipError.unsupportedMethod, ZipError.inflatedTooLarge, ZipError.pathTraversal:
        String(spoken: "This kind of archive does not open here. Share it to another app.")
    default: describe(error)
    }
    return Failure(title: String(spoken: "The file did not open"), text: text)
}
