import KeywardKit
import SwiftUI
import UniformTypeIdentifiers

struct TransferView: View {
    var body: some View {
        List {
            Section {
                NavigationLink { ExportView() } label: { Label("Export", systemImage: "square.and.arrow.up") }
            } footer: {
                Text("A copy of your own items in a file, in the format of Bitwarden. Items of organizations and attachments stay out.")
            }
            Section {
                NavigationLink { ImportFileView() } label: { Label("Import", systemImage: "square.and.arrow.down") }
            } footer: {
                Text("From Bitwarden and keyward (JSON), Chrome, Passwords by Apple and other managers (CSV).")
            }
        }
        .listSectionSpacing(.compact)
        .page().spokenTitle("Export and import").navigationBarTitleDisplayMode(.inline)
    }
}

/// Goes straight to the place chosen by the person: no copy waits in the app's own files.
private struct VaultDocument: FileDocument {
    static let readableContentTypes = [UTType.json]
    let data: Data
    /// With the time in it: where a file of the same name lay, Files dropped the old one and never wrote the new.
    let name = "keyward-" + Date.now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day().dateSeparator(.omitted).time(includingFractionalSeconds: false).timeSeparator(.omitted))

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

private struct ExportView: View {
    @Environment(AppModel.self) private var model
    @State private var locked = true
    @State private var filePassword = ""
    @State private var again = ""
    @State private var master = ""
    @State private var busy = false
    @State private var failure: Failure?
    @State private var refusal = 0
    @State private var document: VaultDocument?
    @State private var saved = false

    var body: some View {
        List {
            Section {
                Toggle(isOn: $locked) { Label("Lock with a password", systemImage: "lock.doc") }
            } footer: {
                if !locked { Text("Whoever gets this file reads every password in it. Delete it as soon as it is used.").foregroundStyle(.red) }
            }
            if locked {
                Section {
                    SecureField("Password for the file", text: $filePassword).textContentType(.oneTimeCode)
                    SecureField("Once more", text: $again).textContentType(.oneTimeCode)
                } footer: {
                    Text("At least 12 characters. Without this password the file cannot be opened, not even by you.")
                }
            }
            Section {
                SecureField("Master password", text: $master).textContentType(.password)
            }
            if let failure {
                Section { FailureCard(failure: failure).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
            }
            Section {
                PrimaryButton(title: "Save to a file", busy: busy) { Task { await write() } }
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                    .disabled(busy || master.isEmpty)
            }
        }
        .listSectionSpacing(.compact)
        .page().spokenTitle("Export").navigationBarTitleDisplayMode(.inline)
        .refused(refusal)
        .fileExporter(isPresented: Binding { document != nil } set: { if !$0 { document = nil } }, document: document, contentType: .json,
                      defaultFilename: document?.name) { result in
            switch result {
            case .success: saved = true
            case .failure(let error): refuse(Failure(error))
            }
        }
        .alert("The file is saved", isPresented: $saved) { Button("OK") {} }
    }

    private func refuse(_ why: Failure) { failure = why; refusal += 1 }

    private func write() async {
        guard let vault = model.vault else { return }
        if locked {
            guard filePassword.count >= 12 else { return refuse(Failure(title: String(spoken: "The password for the file takes at least 12 characters"), text: "")) }
            guard filePassword == again else { return refuse(Failure(title: String(spoken: "The passwords do not match"), text: "")) }
        }
        busy = true; failure = nil
        defer { busy = false }
        do {
            try await vault.check(password: master)
            let snapshot = try await vault.snapshot(), password = locked ? filePassword : nil
            document = VaultDocument(data: try await Task.detached { try VaultFile.write(snapshot, password: password) }.value)
            master = ""; filePassword = ""; again = ""
        } catch { refuse(Failure(error)) }
    }
}

private struct ImportFileView: View {
    @Environment(AppModel.self) private var model
    @State private var choosing = false
    @State private var file: Data?
    @State private var name = ""
    @State private var password = ""
    @State private var needsPassword = false
    @State private var read: [VaultFile.Entry]?
    @State private var fresh: [VaultFile.Entry] = []
    @State private var busy = false
    @State private var failure: Failure?
    @State private var refusal = 0
    @State private var done = false

    var body: some View {
        List {
            Section {
                Button { choosing = true } label: { Label("Choose a file", systemImage: "folder") }
                if file != nil { Text(verbatim: name).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
            }
            if needsPassword {
                Section { SecureField("Password for the file", text: $password).textContentType(.oneTimeCode) }
            }
            if let read {
                Section {
                    LabeledContent("Items in the file") { Text(read.count, format: .number) }
                    if fresh.count < read.count { LabeledContent("Already in keyward") { Text(read.count - fresh.count, format: .number) } }
                } footer: {
                    Text("After the import delete the file: the passwords in it may be readable by anyone.")
                }
            }
            if let failure {
                Section { FailureCard(failure: failure).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
            }
            if needsPassword {
                button("Open the file") { await open() }.disabled(busy || password.isEmpty)
            } else if !fresh.isEmpty {
                button("Import \(fresh.count)") { await add() }.disabled(busy)
            }
        }
        .listSectionSpacing(.compact)
        .page().spokenTitle("Import").navigationBarTitleDisplayMode(.inline)
        .refused(refusal)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.json, .commaSeparatedText, .plainText]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                file = try Data(contentsOf: url)
                name = url.lastPathComponent
                password = ""
                Task { await open() }
            } catch { refuse(Failure(error)) }
        }
        .alert("Imported", isPresented: $done) { Button("OK") {} }
    }

    private func button(_ title: LocalizedStringKey, _ action: @escaping () async -> Void) -> some View {
        Section {
            PrimaryButton(title: title, busy: busy) { Task { await action() } }
                .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
        }
    }

    private func refuse(_ why: Failure) { failure = why; refusal += 1 }

    private func open() async {
        guard let file, let vault = model.vault else { return }
        busy = true; failure = nil; read = nil; fresh = []
        defer { busy = false }
        do {
            let typed = password.isEmpty ? nil : password
            let entries = try await Task.detached { try VaultFile.read(file, password: typed) }.value
            fresh = VaultFile.new(entries, in: try await vault.snapshot())
            read = entries
            needsPassword = false
        } catch VaultFile.Problem.needsPassword { needsPassword = true } catch {
            if error as? VaultFile.Problem == .wrongPassword { password = "" } else { needsPassword = false }
            refuse(Failure(error))
        }
    }

    private func add() async {
        guard let vault = model.vault else { return }
        busy = true; failure = nil
        defer { busy = false }
        do {
            try await vault.add(fresh)
            await model.sync()
            fresh = []; read = nil; file = nil; password = ""
            done = true
        } catch { refuse(Failure(error)) }
    }
}
