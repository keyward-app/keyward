import KeywardKit
import SwiftUI
import UIKit

/// Files on their way to the server and off it. Lives with the app, not with a screen: leaving the item does not stop them.
/// One at a time: every one of them rewrites the item.
@MainActor @Observable final class ItemFiles {
    struct Upload: Identifiable {
        enum State { case waiting, sending(Double), failed(Failure) }
        let id = UUID()
        let item: Item
        let name: String
        var state = State.waiting
        var small: UIImage?
        /// What the item held when the sending began: anything else of this name is this file.
        var before: Set<String> = []
        var kind: AttachmentKind { AttachmentKind(name) }
    }

    /// Read only when its turn comes: twenty videos at once do not fit in memory.
    struct Source {
        let name: String
        let read: () async throws -> Data
        var done: () -> Void = {}
    }

    private(set) var uploads: [Upload] = []
    private(set) var failures: [String: Failure] = [:]
    let pictures = PhotoStore()
    private var deleting: Set<String> = []
    @ObservationIgnored private var sources: [UUID: (source: Source, vault: Vault)] = [:]
    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var tail: Task<Void, Never>?
    @ObservationIgnored private var awake = UIBackgroundTaskIdentifier.invalid
    @ObservationIgnored private unowned let model: AppModel

    init(model: AppModel) { self.model = model }

    /// Newest first. A file leaves at once when deleted, and comes from its upload only when that is over.
    func listed(_ item: Item) -> [Attachment] {
        let sending = uploads.filter { $0.item.id == item.id && !$0.before.isEmpty }
        return item.attachments.reversed().filter { file in
            !deleting.contains(file.id) && !sending.contains { $0.name == file.fileName && !$0.before.contains(file.id) }
        }
    }

    func waiting(_ item: Item) -> [Upload] { uploads.reversed().filter { $0.item.id == item.id } }

    func add(_ chosen: [Source], to item: Item) {
        guard let vault = model.vault else { return }
        failures[item.id] = nil
        for source in chosen {
            let upload = Upload(item: item, name: source.name)
            uploads.append(upload)
            sources[upload.id] = (source, vault)
            start(upload.id)
        }
    }

    func retry(_ id: UUID) {
        change(id) { $0.state = .waiting }
        start(id)
    }

    func cancel(_ id: UUID) {
        tasks[id]?.cancel()
        finish(id)
    }

    func remove(_ files: [Attachment], from item: Item) {
        guard let vault = model.vault else { return }
        failures[item.id] = nil
        deleting.formUnion(files.map(\.id))
        for file in files {
            queue { [self] in
                do { try await model.write(in: vault) { try await $0.removeAttachment(from: item, attachmentID: file.id) } } catch is CancellationError {} catch {
                    failures[item.id] = describeAttachmentError(error, title: String(spoken: "The file was not deleted"))
                }
                withAnimation { _ = deleting.remove(file.id) }
            }
        }
    }

    /// The vault is closed: nothing opened may stay.
    func clear() {
        if uploads.contains(where: { if case .failed = $0.state { false } else { true } }) {
            model.problem = String(spoken: "The vault was locked before all the files were added.")
        }
        tasks.values.forEach { $0.cancel() }
        uploads.map(\.id).forEach(finish)
        failures = [:]
        pictures.forget()
    }

    private func start(_ id: UUID) {
        if awake == .invalid {
            awake = UIApplication.shared.beginBackgroundTask { [weak self] in self?.rest() }
        }
        tasks[id] = queue { [self] in await send(id) }
    }

    private func rest() {
        guard awake != .invalid else { return }
        UIApplication.shared.endBackgroundTask(awake)
        awake = .invalid
    }

    @discardableResult private func queue(_ work: @escaping () async -> Void) -> Task<Void, Never> {
        let before = tail
        let task = Task {
            await before?.value
            if !Task.isCancelled { await work() }
        }
        tail = task
        return task
    }

    private func send(_ id: UUID) async {
        guard let (source, vault) = sources[id], let upload = uploads.first(where: { $0.id == id }) else { return }
        change(id) { $0.state = .sending(0) }
        do {
            let data = try await source.read()
            guard data.count <= keywardAttachmentSizeLimit else { throw AttachmentError.tooLargeToUpload }
            let small = upload.kind == .media ? await PhotoStore.picture(data, side: 480) : nil
            try Task.checkCancellation()
            let item = upload.item
            // Never empty, so that a first file is told from no answer yet.
            let before = Set((model.snapshot?.items.first { $0.id == item.id } ?? item).attachments.map(\.id)).union([""])
            change(id) { $0.small = small; $0.before = before }
            try await UploadProgress.$report.withValue({ [weak self] part in Task { @MainActor in self?.change(id) { $0.state = .sending(part) } } }) {
                try await model.write(in: vault) { try await $0.uploadAttachment(to: item, name: source.name, plainData: data) }
            }
            if let made = model.snapshot?.items.first(where: { $0.id == item.id })?.attachments.last(where: { $0.fileName == source.name && !before.contains($0.id) }) {
                pictures.keep(data, small, for: made.id)
            }
            finish(id)
        } catch is CancellationError {
            finish(id)
        } catch {
            change(id) { $0.state = .failed(describeAttachmentError(error, title: String(spoken: "The file was not added"))) }
            tasks[id] = nil
            if tasks.isEmpty { rest() }
        }
    }

    private func change(_ id: UUID, _ edit: (inout Upload) -> Void) {
        guard let at = uploads.firstIndex(where: { $0.id == id }) else { return }
        edit(&uploads[at])
    }

    private func finish(_ id: UUID) {
        sources.removeValue(forKey: id)?.source.done()
        tasks[id] = nil
        uploads.removeAll { $0.id == id }
        if tasks.isEmpty { rest() }
    }
}
