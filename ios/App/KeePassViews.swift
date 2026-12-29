import KeywardKdbx
import KeywardKit
import SwiftUI

/// A KeePass file kept among the accounts: where it lies, never its password.
struct KeePassFile: Codable, Identifiable {
    var id = UUID()
    var name: String
    var bookmark: Data

    static var kept: [KeePassFile] {
        get { Shared.defaults.data(forKey: "keepassFiles").flatMap { try? JSONDecoder().decode([KeePassFile].self, from: $0) } ?? [] }
        set { Shared.defaults.set(try? JSONEncoder().encode(newValue), forKey: "keepassFiles") }
    }

    func url() throws -> URL {
        var stale = false
        return try URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale)
    }

    static func mark(_ url: URL) throws -> Data {
        let opened = url.startAccessingSecurityScopedResource()
        defer { if opened { url.stopAccessingSecurityScopedResource() } }
        return try url.bookmarkData()
    }
}

/// A KeePass file opened for reading. What is inside lives in memory only.
@MainActor @Observable final class KeePassSession: Identifiable {
    let id = UUID()
    let name: String
    /// The encrypted file, until it is opened.
    private(set) var data: Data?
    private(set) var file: KdbxFile?

    init(name: String, data: Data) {
        self.name = name
        self.data = data
    }

    func opened(_ file: KdbxFile) {
        self.file = file
        data = nil
    }

    func close() {
        file = nil
        data = nil
    }

    #if DEBUG
    /// Test seam: `-kwKdbx <path>` opens the unlock screen on a file at launch.
    static func forUITesting() -> KeePassSession? {
        guard let path = UserDefaults.standard.string(forKey: "kwKdbx"), let data = FileManager.default.contents(atPath: path) else { return nil }
        return KeePassSession(name: (path as NSString).lastPathComponent, data: data)
    }
    #endif
}

extension AppModel {
    func openKeePass(_ picked: Result<URL, Error>) async {
        do {
            let url = try picked.get()
            let data = try await KeePassReader.read(url)
            // The app may have locked while the file was on its way.
            guard phase == .unlocked else { return }
            keepass = KeePassSession(name: url.lastPathComponent, data: data)
            // The false vault must not show what the real one has.
            if !inDecoy { try keep(url) }
        } catch { problem = kdbxFailure(KdbxProblem(error)).text }
    }
}

extension AppModel {
    /// Also renews the bookmark: the file may have been moved or renamed.
    private func keep(_ url: URL) throws {
        let mark = try KeePassFile.mark(url)
        if let at = keepassFiles.firstIndex(where: { (try? $0.url())?.standardizedFileURL == url.standardizedFileURL }) {
            keepassFiles[at].name = url.lastPathComponent
            keepassFiles[at].bookmark = mark
        } else { keepassFiles.append(KeePassFile(name: url.lastPathComponent, bookmark: mark)) }
    }

    func openKeePass(_ file: KeePassFile) async { await openKeePass(Result { try file.url() }) }
}

enum KeePassReader {
    /// A file kept in iCloud may take long to arrive.
    private static let wait = Duration.seconds(60)

    /// `cancel()` may be called from any thread; it is what ends a read that waits for iCloud.
    private struct Coordinator: @unchecked Sendable { let files = NSFileCoordinator() }

    static func read(_ url: URL) async throws -> Data {
        let coordinator = Coordinator()
        return try await withThrowingTaskGroup(of: Data.self) { group in
            defer { group.cancelAll() }
            group.addTask {
                try await withTaskCancellationHandler {
                    try await Task.detached { try readNow(url, coordinator) }.value
                } onCancel: { coordinator.files.cancel() }
            }
            group.addTask {
                try await Task.sleep(for: wait)
                throw KdbxProblem.unreadable
            }
            return try await group.next() ?? Data()
        }
    }

    private static func readNow(_ url: URL, _ coordinator: Coordinator) throws -> Data {
        let opened = url.startAccessingSecurityScopedResource()
        #if DEBUG
        // Test seam: a file of the Mac has no scope to open.
        let known = url.lastPathComponent == UserDefaults.standard.string(forKey: "kwKdbxAdd").map { ($0 as NSString).lastPathComponent }
        guard opened || known else { throw KdbxProblem.unreadable }
        #else
        guard opened else { throw KdbxProblem.unreadable }
        #endif
        defer { url.stopAccessingSecurityScopedResource() }
        var failure: Error?
        var data = Data()
        var coordination: NSError?
        coordinator.files.coordinate(readingItemAt: url, options: .withoutChanges, error: &coordination) { readable in
            do {
                let size = try readable.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard KdbxLimits.fits(size) else { throw KdbxProblem.tooBig }
                data = try Data(contentsOf: readable)
            } catch { failure = error }
        }
        if let error = failure ?? coordination { throw KdbxProblem(error) }
        return data
    }
}

func kdbxFailure(_ problem: KdbxProblem) -> Failure {
    let text = switch problem {
    case .wrongCredentials: String(spoken: "The password or the key file is wrong. Check both and try again.")
    case .badKeyFile: String(spoken: "The key file cannot be read. Choose another one.")
    case .notKeePass: String(spoken: "This is not a KeePass file.")
    case .unsupportedVersion: String(spoken: "This version of the KeePass format is not supported.")
    case .damaged: String(spoken: "The file is damaged and cannot be opened.")
    case .tooMuchMemory: String(spoken: "To unlock this file, a phone would need more memory than it can give.")
    case .tooBig: String(spoken: "The file is larger than 64 MB, too large to open on the phone.")
    case .attachmentTooLarge: String(spoken: "The attachment is larger than 25 MB, too large to open on the phone.")
    case .totpUnreadable: String(spoken: "The one-time code in this entry cannot be read.")
    case .unreadable: String(spoken: "The file could not be read.")
    }
    return Failure(title: String(spoken: "The file did not open"), text: text)
}

/// Unlock, then browse. Closing it, by hand or by the app locking, drops the file.
struct KeePassSheet: View {
    let session: KeePassSession
    @Environment(AppModel.self) private var model
    @State private var path: [KdbxEntry] = []

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let file = session.file { KeePassList(name: session.name, file: file, path: $path) } else { KeePassUnlock(session: session) }
            }
            .bar { ToolbarItem(placement: .cancellationAction) { Button("Close") { model.closeKeePass() } } }
        }
    }
}

private struct KeePassUnlock: View {
    let session: KeePassSession
    @State private var password = ""
    @State private var keyFile: (name: String, data: Data)?
    @State private var choosing = false
    @State private var busy = false
    @State private var failure: Failure?
    @State private var refusals = 0

    private var canOpen: Bool { !password.isEmpty || keyFile != nil }

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 10) {
                Monogram(name: session.name, icon: "lock.doc", size: 96, main: true)
                Text(verbatim: session.name).font(.kwSub.weight(.semibold)).multilineTextAlignment(.center).lineLimit(2).truncationMode(.middle)
                Text("Read only").font(.kwSmall).foregroundStyle(.secondary)
            }
            .padding(.top, 12)
            Field(title: "Password", text: $password, secret: true, wrong: failure != nil).refused(refusals)
            keyRow
            FailureCard(failure: failure)
            Spacer(minLength: 0)
            PrimaryButton(title: "Open", busy: busy) { Task { await open() } }.disabled(!canOpen)
        }
        .padding(16).fitted()
        .page().navigationBarTitleDisplayMode(.inline).spokenTitle("KeePass file")
        .disabled(busy)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.data]) { picked in Task { await choose(picked) } }
        #if DEBUG
        .task {
            let defaults = UserDefaults.standard
            guard let typed = defaults.string(forKey: "kwKdbxPassword") else { return }
            password = typed
            if defaults.bool(forKey: "kwKdbxOpen") { await open() }
        }
        #endif
    }

    @ViewBuilder private var keyRow: some View {
        if let keyFile {
            HStack(spacing: 12) {
                Image(decorative: "key.horizontal").foregroundStyle(Theme.accent).frame(width: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Key file").font(.kwSmall).foregroundStyle(.secondary)
                    Text(verbatim: keyFile.name).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
                Button { self.keyFile = nil } label: { Image("xmark.circle.fill").foregroundStyle(.secondary).frame(width: 44, height: 44) }
                    .buttonStyle(.plain).accessibilityLabel(Text("Remove the key file"))
            }
            .padding(.horizontal, 14).frame(minHeight: 56).background(Theme.cell, in: .rect(cornerRadius: Theme.control))
        } else {
            Button { choosing = true } label: {
                Label("Add a key file", image: "key.horizontal").frame(maxWidth: .infinity, minHeight: 38)
            }
            .glassButton().foregroundStyle(.primary)
        }
    }

    private func choose(_ picked: Result<URL, Error>) async {
        do {
            let url = try picked.get()
            keyFile = (url.lastPathComponent, try await KeePassReader.read(url))
            failure = nil
        } catch { failure = kdbxFailure(KdbxProblem(error)) }
    }

    private func open() async {
        guard canOpen, let data = session.data else { return }
        busy = true
        failure = nil
        defer { busy = false }
        let typed = password, key = keyFile?.data
        let result = await Task.detached { Result { try KdbxBrowse.open(data: data, password: typed, keyFile: key) } }.value
        switch result {
        case .success(let file):
            password = ""
            keyFile = nil
            session.opened(file)
        case .failure(let error):
            failure = kdbxFailure(KdbxProblem(error))
            refusals += 1
        }
    }
}

private struct KeePassList: View {
    let name: String
    let file: KdbxFile
    @Binding var path: [KdbxEntry]
    @State private var query = ""

    private var listing: KdbxListing { KdbxBrowse.listing(file.entries, query: query) }

    var body: some View {
        let listing = listing
        Panels {
            ForEach(listing.sections, id: \.title) { section in
                Section(section.title.isEmpty ? String(spoken: "No group") : section.title) { rows(section.entries) }
            }
            if !listing.trash.isEmpty { Section("Recycle bin") { rows(listing.trash) } }
        }
        .listSectionSpacing(.compact).page().navigationBarTitleDisplayMode(.inline)
        .alwaysSearchable($query)
        .overlay {
            if file.entries.isEmpty {
                Empty("This file has no entries")
            } else if listing.sections.isEmpty, listing.trash.isEmpty {
                Empty("Nothing found for “\(query)”", scene: .nothing)
            }
        }
        .bar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    Text(verbatim: name).font(.kwHeading).lineLimit(1).truncationMode(.middle)
                    Text("Read only").font(.kwTiny).foregroundStyle(.secondary)
                }
            }
        }
        .navigationDestination(for: KdbxEntry.self) { KeePassEntryView(file: file, entry: $0) }
        #if DEBUG
        .onAppear {
            guard let title = UserDefaults.standard.string(forKey: "kwKdbxEntry"), path.isEmpty,
                  let entry = file.entries.first(where: { $0.title == title || (title == "*" && $0.hasTOTP && !$0.attachments.isEmpty) }) else { return }
            path = [entry]
        }
        #endif
    }

    private func rows(_ entries: [KdbxEntry]) -> some View {
        ForEach(entries) { entry in
            NavigationLink(value: entry) {
                HStack(spacing: 12) {
                    Monogram(name: entry.title ?? "")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: entry.title ?? String(spoken: "Untitled")).lineLimit(1)
                        if let user = entry.username, !user.isEmpty { Text(verbatim: user).font(.kwSmall).foregroundStyle(.secondary).lineLimit(1) }
                    }
                }
                .frame(minHeight: 44)
            }
        }
    }
}

private struct KeePassEntryView: View {
    let file: KdbxFile
    let entry: KdbxEntry
    @Environment(AppModel.self) private var model
    @State private var totp: TOTP?
    @State private var totpBroken = false
    @State private var notes: String?
    @State private var fields: [KdbxField] = []
    @State private var downloading: String?
    @State private var failure: Failure?
    @State private var viewer: AttachmentViewer?

    private var url: URL? {
        guard let text = entry.url, let url = URL(string: text.contains("://") ? text : "https://" + text),
              ["http", "https"].contains(url.scheme) else { return nil }
        return url
    }

    var body: some View {
        VStack(spacing: 20) {
            VStack(spacing: 10) {
                Monogram(name: entry.title ?? "", size: 96, main: true)
                Text(verbatim: entry.title ?? String(spoken: "Untitled")).font(.kwLarge.weight(.bold)).multilineTextAlignment(.center)
                if !entry.group.isEmpty { Text(verbatim: entry.group).font(.kwSecond).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity)
            if entry.inRecycleBin { note("This entry is in the recycle bin.", icon: "trash") }
            if entry.expires.map({ $0 < .now }) == true { note("This entry has expired.", icon: "calendar.badge.exclamationmark", red: true) }
            Card {
                if let user = entry.username, !user.isEmpty { ValueRow(title: Text("Username"), value: user) { $0() } }
                if entry.hasPassword { KeePassValue(title: Text("Password"), secret: true) { try file.password(for: entry.id) } }
                if let link = entry.url, !link.isEmpty { ValueRow(title: Text("Address"), value: link, link: url) { $0() } }
                if entry.hasTOTP { code }
                ForEach(fields, id: \.name) { field in
                    KeePassValue(title: Text(verbatim: field.name), secret: field.protected) { try file.fieldValue(for: entry.id, name: field.name) }
                }
                if let notes, !notes.isEmpty { ValueRow(title: Text("Notes"), unseen: true, value: notes) { $0() } }
            }
            if entry.hasPasskey { note("A passkey is stored in this entry. It cannot be used from here.", icon: "person.badge.key") }
            if !entry.attachments.isEmpty { attachments }
            details
            Text("Read only").font(.kwSmall).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(16).fitted()
        .page().navigationBarTitleDisplayMode(.inline)
        .task { load() }
        .onDisappear { totp = nil; notes = nil; fields = [] }
        .sheet(item: $viewer) { v in
            AttachmentViewerSheet(viewer: v).onDisappear { AttachmentTempStore.shared.delete(v.url) }
        }
    }

    private var code: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("One-time code").font(.kwSmall).foregroundStyle(.secondary)
            if let totp { CodeLine(totp: totp) } else if totpBroken {
                Text(verbatim: kdbxFailure(.totpUnreadable).text).font(.kwSecond).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var details: some View {
        let tags = entry.tags.filter { !$0.isEmpty }
        if !tags.isEmpty || entry.expires != nil || entry.modified != nil {
            Card {
                if !tags.isEmpty { info(Text("Tags"), Text(verbatim: tags.joined(separator: ", "))) }
                if let expires = entry.expires { info(Text("Expires"), Text(expires, format: .dateTime.day().month().year().hour().minute())) }
                if let modified = entry.modified { info(Text("Modified"), Text(modified, format: .dateTime.day().month().year().hour().minute())) }
            }
        }
    }

    private func info(_ title: Text, _ value: Text) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            title.font(.kwSmall).foregroundStyle(.secondary)
            value
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func note(_ text: LocalizedStringKey, icon: String, red: Bool = false) -> some View {
        HStack(spacing: 12) {
            Image(decorative: icon).foregroundStyle(red ? Theme.rose : Theme.accent).frame(width: 26)
            Text(text).font(.kwSecond).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14).background(red ? Theme.wrong : Theme.cell, in: .rect(cornerRadius: Theme.control))
    }

    private var attachments: some View {
        VStack(spacing: 10) {
            Card {
                ForEach(entry.attachments, id: \.name) { attachment in
                    Button { model.secret { open(attachment) } } label: {
                        HStack(spacing: 12) {
                            Image(decorative: fileIcon(attachment.name)).font(.kwSub).foregroundStyle(Theme.accent).frame(width: 30)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: attachment.name).lineLimit(2).multilineTextAlignment(.leading)
                                Text(Int64(clamping: attachment.size), format: .byteCount(style: .file)).font(.kwSmall).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            if downloading == attachment.name { ProgressView() } else { Image(decorative: "arrow.down.circle").foregroundStyle(.secondary) }
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(Press()).foregroundStyle(.primary).disabled(downloading != nil)
                }
            }
            FailureCard(failure: failure)
        }
    }

    private func load() {
        notes = (try? file.notes(for: entry.id)).flatMap { $0 }.map { String(decoding: $0, as: UTF8.self) }
        fields = (try? file.fields(for: entry.id)) ?? []
        guard entry.hasTOTP else { return }
        do {
            totp = try file.totpURI(for: entry.id).flatMap(TOTP.init)
            totpBroken = totp == nil
        } catch { totpBroken = true }
    }

    private func open(_ attachment: KdbxAttachment) {
        guard downloading == nil else { return }
        downloading = attachment.name
        failure = nil
        let id = entry.id
        Task {
            defer { downloading = nil }
            do {
                let file = file
                let data = try await Task.detached { try file.attachment(for: id, name: attachment.name, maxBytes: KdbxLimits.maxAttachment) }.value
                guard let data else { return }
                let url = try AttachmentTempStore.shared.write(data, suggestedName: attachment.name)
                viewer = AttachmentViewer(url: url, fileName: attachment.name, size: Int64(data.count), data: data)
            } catch { failure = kdbxFailure(KdbxProblem(error)) }
        }
    }
}

/// A value read from the file only when it is shown or copied, and forgotten when hidden or the screen goes.
private struct KeePassValue: View {
    let title: Text
    var secret = false
    let fetch: () throws -> Data?
    @State private var shown: String?
    @Environment(AppModel.self) private var model
    @Environment(\.isSceneCaptured) private var captured
    @Environment(\.scenePhase) private var scene

    var body: some View {
        HStack(spacing: 0) {
            Button(action: copy) {
                VStack(alignment: .leading, spacing: 2) {
                    title.font(.kwSmall).foregroundStyle(.secondary)
                    Group {
                        if let shown, !captured { Unseen(shown).accessibilityElement().accessibilityLabel(Text(verbatim: shown)) }
                        else { Text(verbatim: "••••••••••") }
                    }
                    .font(.kwMono).multilineTextAlignment(.leading).privacySensitive()
                }
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityHint(Text("Copies the value"))
            if secret, !captured {
                Button { if shown == nil { model.secret(show) } else { shown = nil } } label: {
                    Image(decorative: shown == nil ? "eye" : "eye.slash").foregroundStyle(.secondary).frame(width: 44, height: 44)
                }
                .buttonStyle(.plain).accessibilityLabel(Text(shown == nil ? "Show" : "Hide"))
            }
        }
        .task { if !secret { show() } }
        .onChange(of: scene) { _, now in if secret, now != .active { shown = nil } }
        .onDisappear { shown = nil }
    }

    private func show() { shown = (try? fetch()).flatMap { $0 }.map { String(decoding: $0, as: UTF8.self) } }

    private func copy() {
        let work = { if let value = try? fetch() { Shared.copy(String(decoding: value, as: UTF8.self)) } }
        if secret { model.secret(work) } else { work() }
    }
}
