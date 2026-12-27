import ImageIO
import KeywardKit
import PDFKit
import SwiftUI
import UIKit

/// Opened pictures. They live in memory only and go away when the vault is locked.
@MainActor @Observable final class PhotoStore {
    private(set) var small: [String: UIImage] = [:]
    private(set) var failed: Set<String> = []
    @ObservationIgnored private var loading: [String: Task<Data, any Error>] = [:]
    @ObservationIgnored private let files = NSCache<NSString, NSData>()

    init() { files.totalCostLimit = 120 << 20 }

    func data(_ photo: Attachment, of item: Item, from vault: Vault?) async throws -> Data {
        if let kept = files.object(forKey: photo.id as NSString) { return kept as Data }
        if let task = loading[photo.id] { return try await task.value }
        guard let vault else { throw CancellationError() }
        let task = Task { try await vault.downloadAttachment(photo, cipherID: item.id) }
        loading[photo.id] = task
        defer { loading[photo.id] = nil }
        let data = try await task.value
        files.setObject(data as NSData, forKey: photo.id as NSString, cost: data.count)
        return data
    }

    func loadSmall(_ photo: Attachment, of item: Item, from vault: Vault?) async {
        guard small[photo.id] == nil else { return }
        failed.remove(photo.id)
        do {
            let data = try await data(photo, of: item, from: vault)
            guard let image = photo.kind == .pdf ? await Self.firstPage(data) : await Self.picture(data, side: 480) else { throw AttachmentError.badFormat }
            small[photo.id] = image
        } catch is CancellationError {
        } catch { failed.insert(photo.id) }
    }

    nonisolated static func firstPage(_ data: Data) async -> UIImage? {
        await Task.detached(priority: .userInitiated) { PDFDocument(data: data)?.page(at: 0)?.thumbnail(of: CGSize(width: 240, height: 340), for: .cropBox) }.value
    }

    /// A file just sent need not be fetched back.
    func keep(_ data: Data, _ image: UIImage?, for id: String) {
        files.setObject(data as NSData, forKey: id as NSString, cost: data.count)
        if let image { small[id] = image }
    }

    func forget() {
        loading.values.forEach { $0.cancel() }
        files.removeAllObjects()
        small = [:]
        failed = []
    }

    /// Decodes no more pixels than are shown: a 48 MP photo takes 200 MB whole.
    nonisolated static func picture(_ data: Data, side: Int) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                      kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                      kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: side,
                  ] as CFDictionary) else { return nil }
            return UIImage(cgImage: image)
        }.value
    }
}

extension Attachment {
    /// An animated GIF is left to the system viewer, which plays it.
    var isPhoto: Bool { ["jpg", "jpeg", "png", "heic", "heif", "webp", "bmp", "tif", "tiff"].contains((fileName as NSString).pathExtension.lowercased()) }
}

struct PhotoGrid: View {
    let uploads: [ItemFiles.Upload]
    let photos: [Attachment]
    let owner: (Attachment) -> Item?
    /// Kept shut: the item asks for the password first.
    let locked: (Attachment) -> Bool
    let space: Namespace.ID
    /// Nil while nothing is being selected.
    let selected: Set<String>?
    /// Nil when the item is read-only.
    let remove: ((Attachment) -> Void)?
    let open: (Attachment) -> Void
    @Environment(AppModel.self) private var model

    private var store: PhotoStore { model.files.pictures }

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 3), spacing: 2) {
            ForEach(uploads) { upload in
                Rectangle().fill(Theme.cell).aspectRatio(1, contentMode: .fit)
                    .overlay {
                        if let small = upload.small {
                            Unseen(fills: true) { Color.clear.overlay { Image(uiImage: small).resizable().scaledToFill() }.clipped() }.overlay(.black.opacity(0.35))
                        }
                    }
                    .overlay { UploadBadge(upload: upload, onPicture: upload.small != nil) }
                    .clipped()
            }
            ForEach(photos) { photo in
                Button { open(photo) } label: { tile(photo) }
                    .buttonStyle(Press())
                    .matchedTransitionSource(id: photo.id, in: space)
                    .contextMenu {
                        if selected == nil {
                            Button("Open", systemImage: "eye") { open(photo) }
                            if let remove, !locked(photo), owner(photo)?.canEdit == true { Button("Delete", systemImage: "trash", role: .destructive) { remove(photo) } }
                        }
                    }
                    .accessibilityLabel(photo.isPhoto ? Text("Photo \(photo.fileName)") : Text(verbatim: photo.fileName))
                    .accessibilityAddTraits(selected?.contains(photo.id) == true ? .isSelected : [])
                    .task(id: photo.id) { if photo.isPhoto, !locked(photo), let item = owner(photo) { await store.loadSmall(photo, of: item, from: model.vault) } }
            }
        }
        .clipShape(.rect(cornerRadius: Theme.card))
    }

    private func tile(_ photo: Attachment) -> some View {
        Rectangle().fill(Theme.cell).aspectRatio(1, contentMode: .fit)
            .overlay {
                if locked(photo) { Image(systemName: "lock").font(.title2).foregroundStyle(.secondary) }
                else if !photo.isPhoto {
                    VStack(spacing: 8) {
                        Image(systemName: "play.circle.fill").font(.largeTitle).foregroundStyle(Theme.accent)
                        Text(photo.size, format: .byteCount(style: .file)).font(.caption).foregroundStyle(.secondary)
                    }
                } else if let image = store.small[photo.id] {
                    Unseen(fills: true) { Color.clear.overlay { Image(uiImage: image).resizable().scaledToFill() }.clipped() }.accessibilityHidden(true)
                } else if store.failed.contains(photo.id) {
                    Image(systemName: "photo.badge.exclamationmark").font(.title2).foregroundStyle(.secondary)
                } else { ProgressView().tint(Theme.accent) }
            }
            .overlay(alignment: .topTrailing) {
                if let selected {
                    let on = selected.contains(photo.id)
                    ZStack(alignment: .topTrailing) {
                        if on { Theme.accent.opacity(0.25) }
                        SelectionMark(on: on, onPicture: true).padding(7)
                    }
                }
            }
            .clipped().contentShape(.rect).accessibilityElement(children: .ignore)
    }
}

struct SelectionMark: View {
    let on: Bool
    var onPicture = false

    var body: some View {
        Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.title2)
            .symbolRenderingMode(.palette)
            .foregroundStyle(on ? .white : onPicture ? .white : .secondary, on ? Theme.accent : .clear)
            .background { if onPicture, !on { Circle().fill(.black.opacity(0.25)) } }
    }
}

/// How far a file is: a touch stops it, or tries again after a refusal.
struct UploadBadge: View {
    let upload: ItemFiles.Upload
    var onPicture = false
    @Environment(AppModel.self) private var model

    private var part: Double { if case .sending(let part) = upload.state { part } else { 0 } }

    var body: some View {
        if case .failed(let failure) = upload.state {
            Menu {
                Section(failure.title + ". " + failure.text) {
                    Button("Try again", systemImage: "arrow.clockwise") { model.files.retry(upload.id) }
                    Button("Remove", systemImage: "xmark", role: .destructive) { model.files.cancel(upload.id) }
                }
            } label: {
                Image(systemName: "exclamationmark.arrow.circlepath").font(.title2.weight(.semibold)).foregroundStyle(onPicture ? .white : .red)
                    .frame(width: 48, height: 48).contentShape(.rect)
            }
            .accessibilityLabel(Text("\(upload.name) was not added"))
        } else {
            Button { model.files.cancel(upload.id) } label: {
                ZStack {
                    Circle().stroke((onPicture ? Color.white : Theme.accent).opacity(0.25), lineWidth: 3)
                    Circle().trim(from: 0, to: max(0.04, part)).stroke(onPicture ? Color.white : Theme.accent, style: .init(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90)).animation(.linear(duration: 0.2), value: part)
                    // All is sent: the server is writing it down, too late to stop.
                    if part < 1 { Image(systemName: "xmark").font(.footnote.weight(.bold)).foregroundStyle(onPicture ? .white : Theme.accent) }
                }
                .frame(width: 34, height: 34).frame(width: 48, height: 48).contentShape(.rect)
            }
            .buttonStyle(Press()).disabled(part >= 1)
            .accessibilityLabel(Text("Stop adding \(upload.name)")).accessibilityValue(Text(part, format: .percent.precision(.fractionLength(0))))
        }
    }
}

/// Photos over the whole screen: swipe for the next one, pinch or tap twice to zoom, tap to hide the buttons, pull down to close.
struct PhotoViewer: View {
    let photos: [Attachment]
    let owner: (Attachment) -> Item?
    let store: PhotoStore
    let space: Namespace.ID
    let remove: ((Attachment) async throws -> Void)?
    @State private var current: String
    @State private var bare = false
    @State private var shared: URL?
    @State private var deleting = false
    @State private var busy = false
    @State private var failure: Failure?
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model

    init(photos: [Attachment], first: String, owner: @escaping (Attachment) -> Item?, store: PhotoStore, space: Namespace.ID, remove: ((Attachment) async throws -> Void)?) {
        (self.photos, self.owner, self.store, self.space, self.remove) = (photos, owner, store, space, remove)
        _current = State(initialValue: first)
    }

    private var index: Int? { photos.firstIndex { $0.id == current } }

    var body: some View {
        TabView(selection: $current) {
            ForEach(photos) { photo in
                PhotoPage(photo: photo, item: owner(photo), store: store, active: photo.id == current) { withAnimation(.easeOut(duration: 0.2)) { bare.toggle() } }
                    .ignoresSafeArea().tag(photo.id)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .background(.black).ignoresSafeArea()
        .overlay(alignment: .top) { if !bare { top } }
        .overlay(alignment: .bottom) { if !bare { bottom } }
        .environment(\.colorScheme, .dark)
        .statusBarHidden(bare)
        .navigationTransition(.zoom(sourceID: current, in: space))
        .task(id: current) { await prepare() }
        .onDisappear(perform: dropShared)
    }

    private var top: some View {
        HStack {
            round("xmark", "Close") { dismiss() }
            Spacer()
            if photos.count > 1, let index {
                Text("\(index + 1) of \(photos.count)").font(.subheadline.weight(.semibold)).monospacedDigit()
                    .padding(.horizontal, 14).frame(minHeight: 36).background(.ultraThinMaterial, in: .capsule)
            }
            Spacer()
            Color.clear.frame(width: 44, height: 44)
        }
        .foregroundStyle(.white).padding(.horizontal, 16).padding(.top, 4)
    }

    private var bottom: some View {
        VStack(spacing: 12) {
            FailureCard(failure: failure)
            HStack {
                if let shared {
                    ShareLink(item: shared) { icon("square.and.arrow.up") }.accessibilityLabel(Text("Share"))
                } else { icon("square.and.arrow.up").opacity(0.4).accessibilityHidden(true) }
                Spacer()
                if let index {
                    Text(verbatim: photos[index].fileName).font(.footnote).lineLimit(1).truncationMode(.middle)
                        .padding(.horizontal, 12).frame(minHeight: 32).background(.ultraThinMaterial, in: .capsule)
                }
                Spacer()
                if remove == nil || index.flatMap({ owner(photos[$0]) })?.canEdit != true { Color.clear.frame(width: 44, height: 44) }
                else if busy { ProgressView().frame(width: 44, height: 44) }
                else {
                    round("trash", "Delete") { deleting = true }
                        .confirmationDialog(Text("Delete \u{201c}\(index.map { photos[$0].fileName } ?? "")\u{201d}?"), isPresented: $deleting, titleVisibility: .visible) {
                            Button("Delete", role: .destructive, action: deleteCurrent)
                            Button("Cancel", role: .cancel) {}
                        }
                }
            }
        }
        .foregroundStyle(.white).padding(.horizontal, 16).padding(.bottom, 8)
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name).font(.body.weight(.semibold)).frame(width: 44, height: 44)
            .background(.ultraThinMaterial, in: .circle).contentShape(.circle)
    }

    private func round(_ name: String, _ label: LocalizedStringKey, _ work: @escaping () -> Void) -> some View {
        Button(action: work) { icon(name) }.buttonStyle(Press()).accessibilityLabel(Text(label))
    }

    private func dropShared() {
        if let shared { AttachmentTempStore.shared.delete(shared) }
        shared = nil
    }

    /// The share sheet takes a file; only the photo on the screen has one.
    private func prepare() async {
        dropShared()
        failure = nil
        guard let index, let item = owner(photos[index]), let data = try? await store.data(photos[index], of: item, from: model.vault), !Task.isCancelled else { return }
        shared = try? AttachmentTempStore.shared.write(data, suggestedName: photos[index].fileName)
    }

    private func deleteCurrent() {
        guard let index, let remove else { return }
        let photo = photos[index]
        let next = index + 1 < photos.count ? photos[index + 1].id : index > 0 ? photos[index - 1].id : nil
        busy = true
        failure = nil
        Task {
            defer { busy = false }
            do {
                try await remove(photo)
                if let next { current = next } else { dismiss() }
            } catch is CancellationError {
            } catch { failure = describeAttachmentError(error, title: String(spoken: "The file was not deleted")) }
        }
    }
}

private struct PhotoPage: View {
    let photo: Attachment
    let item: Item?
    let store: PhotoStore
    let active: Bool
    let tapped: () -> Void
    @State private var image: UIImage?
    @State private var failure: Failure?
    @Environment(AppModel.self) private var model

    var body: some View {
        ZStack {
            Color.black.contentShape(.rect).onTapGesture(perform: tapped)
            if let shown = image ?? store.small[photo.id] {
                Unseen(touchable: true, fills: true) { ZoomImage(image: shown, active: active, tapped: tapped) }
                    .accessibilityElement().accessibilityLabel(Text(verbatim: photo.fileName)).accessibilityAddTraits(.isImage)
            }
            if let failure { FailureCard(failure: failure).padding(24) }
            else if image == nil { ProgressView().tint(.white).allowsHitTesting(false) }
        }
        .task {
            guard image == nil, let item else { return }
            do {
                guard let full = await PhotoStore.picture(try await store.data(photo, of: item, from: model.vault), side: 4096) else { throw AttachmentError.badFormat }
                image = full
            } catch is CancellationError {
            } catch { failure = describeAttachmentError(error) }
        }
    }
}

private struct ZoomImage: UIViewRepresentable {
    let image: UIImage
    let active: Bool
    let tapped: () -> Void

    func makeUIView(context: Context) -> ZoomView { ZoomView() }

    func updateUIView(_ view: ZoomView, context: Context) {
        view.tapped = tapped
        view.show(image)
        if !active { view.zoomScale = 1 }
    }
}

final class ZoomView: UIScrollView, UIScrollViewDelegate {
    var tapped: () -> Void = {}
    private let picture = UIImageView()
    private var laidOut = CGSize.zero

    init() {
        super.init(frame: .zero)
        delegate = self
        maximumZoomScale = 5
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        // At rest the finger belongs to the pages and to the pull that closes them.
        isScrollEnabled = false
        addSubview(picture)
        let twice = UITapGestureRecognizer(target: self, action: #selector(tapTwice))
        twice.numberOfTapsRequired = 2
        let once = UITapGestureRecognizer(target: self, action: #selector(tap))
        once.require(toFail: twice)
        addGestureRecognizer(twice)
        addGestureRecognizer(once)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ image: UIImage) {
        guard picture.image !== image else { return }
        // The small copy gives way to the full one in place: same shape, same zoom.
        let old = picture.image?.size
        picture.image = image
        if let old, abs(old.width / old.height - image.size.width / image.size.height) < 0.02 { return }
        laidOut = .zero
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let size = picture.image?.size, bounds.width > 0, bounds.size != laidOut {
            laidOut = bounds.size
            zoomScale = 1
            let fit = min(bounds.width / size.width, bounds.height / size.height)
            picture.frame = CGRect(x: 0, y: 0, width: size.width * fit, height: size.height * fit)
            contentSize = picture.frame.size
        }
        center()
    }

    private func center() {
        let x = max(0, (bounds.width - contentSize.width) / 2), y = max(0, (bounds.height - contentSize.height) / 2)
        let inset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
        if contentInset != inset { contentInset = inset }
        if !isScrollEnabled { contentOffset = CGPoint(x: -x, y: -y) }
    }

    func viewForZooming(in _: UIScrollView) -> UIView? { picture }

    func scrollViewDidZoom(_: UIScrollView) {
        isScrollEnabled = zoomScale > 1.01
        center()
    }

    @objc private func tap() { tapped() }

    @objc private func tapTwice(_ touch: UITapGestureRecognizer) {
        if zoomScale > 1.01 { return setZoomScale(1, animated: true) }
        let at = touch.location(in: picture), side = CGSize(width: bounds.width / 2.5, height: bounds.height / 2.5)
        zoom(to: CGRect(x: at.x - side.width / 2, y: at.y - side.height / 2, width: side.width, height: side.height), animated: true)
    }
}
