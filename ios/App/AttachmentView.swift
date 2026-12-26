import KeywardKit
import PhotosUI
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Files of an item

/// The files of one item, or of the whole vault when `item` is nil.
struct AttachmentsScreen: View {
    let item: Item?
    /// Asks for the master password first when the item wants it.
    let allow: (@escaping () -> Void) -> Void
    @Environment(AppModel.self) private var model
    @State private var downloading: String?
    @State private var failure: Failure?
    @State private var viewer: AttachmentViewer?
    @State private var choosesFile = false
    @State private var choosesPhoto = false
    @State private var picked: [PhotosPickerItem] = []
    @State private var capture: Capture?
    @State private var shown: Attachment?
    @State private var chosen: AttachmentKind?
    /// Nil while nothing is being selected.
    @State private var selected: Set<String>?
    @State private var asking: [Attachment] = []
    @State private var holders: [Item] = []
    @State private var query = ""
    @State private var visited: Visited?
    @State private var sharing: Shared?
    @State private var preparing = false
    @Namespace private var space

    private var files: ItemFiles { model.files }
    private var canWrite: Bool { item.map { $0.canEdit && !$0.isTrashed } ?? true }
    private struct Visited: Identifiable, Hashable { let id: String }
    private struct Shared: Identifiable { let id = UUID(); let files: [URL] }

    var body: some View {
        if item == nil {
            content.searchable(text: $query, prompt: "File or item name").refreshable { await model.sync() }
                // Reading them opens every item: not on each redraw.
                .task(id: model.items.map { $0.id + $0.changed }) { holders = model.items.filter { !$0.attachments.isEmpty } }
        } else { content }
    }

    private var content: some View {
        let items = item.map { [$0] } ?? holders
        let pairs = items.flatMap { item in files.listed(item).map { (file: $0, item: item) } }
            .filter { query.isEmpty || $0.file.fileName.localizedCaseInsensitiveContains(query) || $0.item.name.localizedCaseInsensitiveContains(query) }
        let owners = Dictionary(pairs.map { ($0.file.id, $0.item) }) { first, _ in first }
        let locked = { (file: Attachment) in item == nil && owners[file.id]?.needsReprompt == true }
        let free = { (file: Attachment) in !locked(file) && owners[file.id]?.canEdit == true && canWrite }
        let touch = { (file: Attachment) in self.touch(file, owners[file.id], locked: locked(file)) }
        let all = pairs.map(\.file), uploads = item.map(files.waiting) ?? files.uploads.reversed()
        let kinds = AttachmentKind.allCases.map { kind in (kind: kind, count: all.count { $0.kind == kind } + uploads.count { $0.kind == kind }) }.filter { $0.count > 0 }
        let tab = kinds.first { $0.kind == chosen }?.kind ?? kinds.first?.kind ?? .file
        let listed = all.filter { $0.kind == tab }, sending = uploads.filter { $0.kind == tab }
        return List {
            if let failure = failure ?? (item.map { files.failures[$0.id] } ?? files.failures.values.first) { plain(FailureCard(failure: failure)) }
            if kinds.count > 1 { plain(AttachmentTabs(kinds: kinds, chosen: tab) { chosen = $0 }) }
            if tab == .media {
                plain(PhotoGrid(uploads: sending, photos: listed, owner: { owners[$0.id] }, locked: locked, space: space, selected: selected, remove: canWrite ? { asking = [$0] } : nil, open: touch))
            } else if !kinds.isEmpty {
                Section {
                    ForEach(sending) { UploadRow(upload: $0) }
                    ForEach(listed) { file in
                        AttachmentRow(attachment: file, place: item == nil ? owners[file.id]?.name : nil, locked: locked(file), page: files.pictures.small[file.id], downloading: downloading == file.id, selected: selected.map { $0.contains(file.id) }) { touch(file) }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                if free(file), selected == nil, let owner = owners[file.id] { Button("Delete", systemImage: "trash", role: .destructive) { files.remove([file], from: owner) } }
                            }
                            .contextMenu {
                                if selected == nil {
                                    Button("Open", systemImage: "eye") { touch(file) }
                                    if item == nil, let owner = owners[file.id] { Button("Show the item", systemImage: "arrow.right.circle") { visited = Visited(id: owner.id) } }
                                    if free(file) { Button("Delete", systemImage: "trash", role: .destructive) { asking = [file] } }
                                }
                            }
                            // Files wait for a touch; a PDF of a sane size is fetched for its first page.
                            .task(id: file.id) { if file.kind == .pdf, file.size < 10 << 20, !locked(file), let owner = owners[file.id] { await files.pictures.loadSmall(file, of: owner, from: model.vault) } }
                    }
                }
            }
        }
        .listSectionSpacing(12)
        .overlay {
            if kinds.isEmpty {
                ContentUnavailableView("No files yet", systemImage: "paperclip", description: item == nil ? Text("Files are added on the screen of an item.") : canWrite ? Text("Photos, scans and documents are encrypted like the passwords.") : nil)
            }
        }
        .page().navigationTitle(item == nil ? "Files" : "Attachments").navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(selected != nil)
        .toolbar {
            if selected != nil {
                ToolbarItem(placement: .cancellationAction) {
                    let ids = Set(listed.filter { !locked($0) }.map(\.id)), whole = ids.isSubset(of: selected ?? [])
                    Button(whole ? "Deselect all" : "Select all") { selected = whole ? selected?.subtracting(ids) : selected?.union(ids) }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { withAnimation { selected = nil } } }
            } else if !all.isEmpty {
                ToolbarItem(placement: .primaryAction) { Button("Select") { withAnimation { selected = [] } } }
            }
        }
        .toolbar(selected == nil ? .automatic : .hidden, for: .tabBar)
        .safeAreaInset(edge: .bottom) { if selected != nil || (item != nil && canWrite) { bar(all, owners, free).padding(.horizontal, 16).padding(.bottom, 8) } }
        .navigationDestination(item: $visited) { ItemView(id: $0.id) }
        .sheet(item: $sharing) { shared in ShareSheet(files: shared.files).presentationDetents([.medium, .large]).onDisappear { shared.files.forEach(AttachmentTempStore.shared.delete) } }
        .sensoryFeedback(.selection, trigger: selected)
        .alert(asking.count == 1 ? Text("Delete \u{201c}\(asking[0].fileName)\u{201d}?") : Text("Delete the selected files (\(asking.count))?"),
               isPresented: Binding { !asking.isEmpty } set: { if !$0 { asking = [] } }, presenting: asking) { gone in
            Button("Delete", role: .destructive) { withAnimation {
                for (id, some) in Dictionary(grouping: gone, by: { owners[$0.id]?.id }) { if let owner = items.first(where: { $0.id == id }) { files.remove(some, from: owner) } }
                selected = nil
            } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("This cannot be undone.") }
        .photosPicker(isPresented: $choosesPhoto, selection: $picked, maxSelectionCount: 20, selectionBehavior: .ordered, matching: .any(of: [.images, .videos]))
        .fullScreenCover(item: $capture) { capture in
            CaptureView(capture: capture) { data, type in
                add([.init(name: Self.name(capture == .photo ? "photo" : "scan", type)) { data }])
            }
            .ignoresSafeArea()
        }
        .fileImporter(isPresented: $choosesFile, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): add(urls.map(Self.source))
            case .failure(let error): failure = describeAttachmentError(error)
            }
        }
        .onChange(of: picked) { _, photos in
            guard !photos.isEmpty else { return }
            add(photos.enumerated().map { Self.source($1, number: photos.count > 1 ? $0 + 1 : nil) })
            picked = []
        }
        .fullScreenCover(item: $shown) { photo in
            PhotoViewer(photos: all.filter { $0.isPhoto && !locked($0) }, first: photo.id, owner: { owners[$0.id] }, store: files.pictures, space: space, remove: canWrite ? { gone in
                guard let owner = owners[gone.id] else { return }
                try await model.write { try await $0.removeAttachment(from: owner, attachmentID: gone.id) }
            } : nil)
        }
        .sheet(item: $viewer) { v in
            AttachmentViewerSheet(viewer: v)
                .onDisappear { AttachmentTempStore.shared.delete(v.url) }
        }
        .onChange(of: model.phase) { _, phase in
            if phase != .unlocked { viewer = nil; capture = nil; shown = nil; sharing = nil }
        }
    }

    private func plain(_ content: some View) -> some View {
        Section { content.listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden) }
    }

    /// Every way to add is one touch away, wherever the list is scrolled.
    @ViewBuilder private func bar(_ all: [Attachment], _ owners: [String: Item], _ free: (Attachment) -> Bool) -> some View {
        if let selected {
            let picked = all.filter { selected.contains($0.id) }, gone = picked.filter(free)
            HStack {
                Button { allow { share(picked, owners) } } label: {
                    Group { if preparing { ProgressView() } else { Label("Share (\(picked.count))", systemImage: "square.and.arrow.up").font(.body.weight(.semibold)) } }
                        .frame(minHeight: 44).padding(.horizontal, 6)
                }
                .glassButton(round: true).disabled(picked.isEmpty || preparing)
                Spacer(minLength: 40)
                if canWrite {
                    Button { asking = gone } label: { Label("Delete (\(gone.count))", systemImage: "trash").font(.body.weight(.semibold)).frame(minHeight: 44).padding(.horizontal, 6) }
                        .glassButton(prominent: true, round: true).tint(.red).disabled(gone.isEmpty)
                }
            }
        } else {
            HStack(spacing: 10) {
                way("Photo", "photo.on.rectangle") { choosesPhoto = true }
                if Capture.hasCamera { way("Camera", "camera") { start(.photo) } }
                if Capture.hasScanner { way("Scan", "doc.viewfinder") { start(.document) } }
                way("File", "folder") { choosesFile = true }
            }
        }
    }

    private func way(_ title: LocalizedStringKey, _ icon: String, _ work: @escaping () -> Void) -> some View {
        Button(action: work) {
            VStack(spacing: 5) {
                Image(systemName: icon).font(.title3).foregroundStyle(Theme.accent).frame(height: 24)
                Text(title).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 50)
        }
        .glassButton().foregroundStyle(.primary)
    }

    private func share(_ picked: [Attachment], _ owners: [String: Item]) {
        preparing = true
        failure = nil
        Task {
            var ready: [URL] = []
            do {
                for file in picked {
                    guard let owner = owners[file.id] else { continue }
                    ready.append(try AttachmentTempStore.shared.write(try await files.pictures.data(file, of: owner, from: model.vault), suggestedName: file.fileName))
                }
                if model.phase == .unlocked { sharing = Shared(files: ready) }
            } catch {
                ready.forEach(AttachmentTempStore.shared.delete)
                if !(error is CancellationError) { failure = describeAttachmentError(error) }
            }
            preparing = false
        }
    }

    private func touch(_ file: Attachment, _ owner: Item?, locked: Bool) {
        guard let owner else { return }
        if selected != nil {
            if locked { return }
            if selected?.remove(file.id) == nil { selected?.insert(file.id) }
        } else if locked { visited = Visited(id: owner.id) }
        else { allow { if file.isPhoto { shown = file } else { open(file, of: owner) } } }
    }

    private func open(_ attachment: Attachment, of item: Item) {
        guard downloading == nil else { return }
        downloading = attachment.id
        failure = nil
        Task {
            defer { downloading = nil }
            do {
                let data = try await files.pictures.data(attachment, of: item, from: model.vault)
                let url = try AttachmentTempStore.shared.write(data, suggestedName: attachment.fileName)
                viewer = AttachmentViewer(url: url, fileName: attachment.fileName, size: attachment.size, data: data)
            } catch is CancellationError {
            } catch {
                failure = describeAttachmentError(error)
            }
        }
    }

    private func start(_ wanted: Capture) {
        failure = nil
        if Capture.isDenied {
            failure = Failure(title: String(spoken: "The camera is not available"), text: String(spoken: "Allow the camera in Settings."))
        } else { capture = wanted }
    }

    private func add(_ sources: [ItemFiles.Source]) {
        guard let item else { return }
        failure = nil
        withAnimation {
            files.add(sources, to: item)
            if let last = sources.last { chosen = AttachmentKind(last.name) }
        }
    }

    /// Two photos of one item are told apart by their time.
    private static func name(_ word: String, _ type: String) -> String {
        "\(word)-\(Date.now.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)-\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)", timeZone: .current, calendar: .init(identifier: .gregorian)))).\(type)"
    }

    private static func source(_ url: URL) -> ItemFiles.Source {
        let opened = url.startAccessingSecurityScopedResource()
        return .init(name: url.lastPathComponent, read: {
            // Checked before reading it into memory.
            if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > keywardAttachmentSizeLimit { throw AttachmentError.tooLargeToUpload }
            return try await Task.detached { try Data(contentsOf: url) }.value
        }, done: { if opened { url.stopAccessingSecurityScopedResource() } })
    }

    private static func source(_ photo: PhotosPickerItem, number: Int?) -> ItemFiles.Source {
        let type = photo.supportedContentTypes.first
        let word = type?.conforms(to: .movie) == true ? "video" : "photo"
        return .init(name: name(number.map { "\(word)-\($0)" } ?? word, type?.preferredFilenameExtension ?? "jpg")) {
            guard let data = try await photo.loadTransferable(type: Data.self) else { throw AttachmentError.badFormat }
            return data
        }
    }
}

struct AttachmentRow: View {
    let attachment: Attachment
    /// The item it belongs to, where files of many are listed.
    var place: String?
    var locked = false
    let page: UIImage?
    let downloading: Bool
    let selected: Bool?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if let selected { SelectionMark(on: selected) }
                FileBadge(attachment: attachment, page: page)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: attachment.fileName)
                        .font(.body).lineLimit(2).multilineTextAlignment(.leading)
                    HStack(spacing: 4) {
                        Text(attachment.size, format: .byteCount(style: .file)).layoutPriority(1)
                        if let place { Text(verbatim: "· " + place).lineLimit(1) }
                    }
                    .font(.footnote).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if locked { Image(systemName: "lock").foregroundStyle(.secondary) }
                if downloading { ProgressView().tint(Theme.accent) }
            }
            .contentShape(.rect)
        }
        .buttonStyle(Press()).foregroundStyle(.primary)
        .disabled(downloading)
        .accessibilityLabel(Text("Open \(attachment.fileName)"))
        .accessibilityAddTraits(selected == true ? .isSelected : [])
    }
}

private struct UploadRow: View {
    let upload: ItemFiles.Upload

    var body: some View {
        HStack(spacing: 12) {
            UploadBadge(upload: upload)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: upload.name).lineLimit(2)
                switch upload.state {
                case .waiting: Text("Waiting").font(.footnote).foregroundStyle(.secondary)
                case .sending: Text("Uploading\u{2026}").font(.footnote).foregroundStyle(.secondary)
                case .failed(let failure): Text(verbatim: failure.title).font(.footnote).foregroundStyle(.red)
                }
            }
        }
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

func describeAttachmentError(_ error: Error, title: String = String(spoken: "The file did not open")) -> Failure {
    switch error {
    case AttachmentError.tooLargeToUpload:
        return Failure(title: String(spoken: "File too large"),
                       text: String(spoken: "The file is larger than 25 MB. Use a smaller file."))
    case AttachmentError.quotaFull:
        return Failure(title: String(spoken: "Quota full"),
                       text: String(spoken: "The organisation\u{2019}s attachment quota is full."))
    case AttachmentError.noAccess:
        return Failure(title: String(spoken: "No access"),
                       text: String(spoken: "The item was not found or the vault is read-only."))
    case APIError.unreachable:
        return Failure(title: String(spoken: "Offline"),
                       text: String(spoken: "Check your connection and try again."))
    default:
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
        return Failure(title: title, text: text)
    }
}
