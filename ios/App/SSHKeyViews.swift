import KeywardKit
import SwiftUI

/// The key of an SSH key item: made here or brought along, never typed. Its public half always comes from the private one.
struct SSHKeySections: View {
    @Binding var draft: ItemDraft
    @Binding var error: Failure?
    /// Held by the form: it does not save meanwhile, and stops this when it closes.
    @Binding var making: Task<Void, Never>?
    @State private var importing = false

    private func value(_ name: String) -> String { draft.values[name] ?? "" }
    private var before: String { draft.original?.value("privateKey") ?? "" }

    var body: some View {
        Section {
            if value("privateKey").isEmpty { Text("There is no key yet: make one or import yours.").foregroundStyle(.secondary) }
            if let kind = SSHKey.algorithm(of: value("publicKey")) { row("Kind", kind) }
            if !value("keyFingerprint").isEmpty { row("Fingerprint", value("keyFingerprint")) }
            if !value("publicKey").isEmpty { row("Public key", value("publicKey")) }
        } footer: {
            if !before.isEmpty, value("privateKey") != before { Text("After saving, the old key is gone. Where it lets you in, add the new public key first.").foregroundStyle(Theme.rose) }
        }
        Section {
            Button { make(.ed25519) } label: { Label("Make an Ed25519 key", image: "key.horizontal") }
            Button { make(.rsa4096) } label: { HStack { Label("Make an RSA 4096 key", image: "key.horizontal"); if making != nil { Spacer(); ProgressView() } } }
            Button { importing = true } label: { Label("Import a private key", image: "square.and.arrow.down") }
            if !value("privateKey").isEmpty, value("publicKey").isEmpty || value("keyFingerprint").isEmpty {
                Button { take { [text = value("privateKey")] in try SSHKey.read(text) } } label: { Label("Work out the public key", image: "arrow.clockwise") }
            }
        } footer: { Text("Ed25519 is short and suits almost every server. RSA is for old ones.") }
        .disabled(making != nil)
        .sheet(isPresented: $importing) { ImportSSHKey { put($0) } }
    }

    private func row(_ title: LocalizedStringKey, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.kwSmall).foregroundStyle(.secondary)
            Text(verbatim: text).font(.kwMono).textSelection(.enabled).lineLimit(4).truncationMode(.middle)
        }
        .frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }

    private func make(_ algorithm: SSHKey.Algorithm) { take { [name = draft.name] in try SSHKey.generate(algorithm, comment: name) } }

    private func take(_ work: @escaping @Sendable () throws -> SSHKey) {
        error = nil
        making = Task {
            let made = await Task.detached(operation: work).result
            guard !Task.isCancelled else { return }
            do { put(try made.get()) } catch { self.error = Failure(error) }
            making = nil
        }
    }

    private func put(_ key: SSHKey) {
        draft.values["privateKey"] = key.privateKey
        draft.values["publicKey"] = key.publicKey
        draft.values["keyFingerprint"] = key.fingerprint
    }
}

struct ImportSSHKey: View {
    let use: (SSHKey) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var choosing = false
    @State private var failure: Failure?
    @State private var refusal = 0

    var body: some View {
        NavigationStack {
            Panels {
                Section {
                    Field(title: "Private key", text: $text, secret: true, mono: true, boxed: false)
                    Button { choosing = true } label: { Label("Choose a file", image: "folder") }
                } footer: { Text("A key of OpenSSH, or RSA in PEM. The file itself stays where it is.") }
                if let failure {
                    Section { FailureCard(failure: failure).bare() }
                }
                Section { PrimaryButton(title: "Import") { read(text) }.bare().disabled(text.isEmpty) }
            }
            .listSectionSpacing(.compact)
            .page().spokenTitle("Import a private key").navigationBarTitleDisplayMode(.inline).refused(refusal)
            .bar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.data]) { picked in
                do {
                    let url = try picked.get(), scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    // No key is so long: a film chosen by mistake is not to be read whole.
                    let file = try FileHandle(forReadingFrom: url)
                    defer { try? file.close() }
                    read(String(decoding: try file.read(upToCount: 100_000) ?? Data(), as: UTF8.self))
                } catch { refuse(error) }
            }
            // Keys lie in a hidden folder.
            .fileDialogBrowserOptions(.includeHiddenFiles)
        }
    }

    private func read(_ text: String) {
        do { use(try SSHKey.read(text)); dismiss() } catch { refuse(error) }
    }

    private func refuse(_ error: any Error) { failure = Failure(error); refusal += 1 }
}
