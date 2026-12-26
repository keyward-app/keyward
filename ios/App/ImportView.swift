import CoreImage.CIFilterBuiltins
import KeywardKit
import SwiftUI
import Vision

struct CodeImport: Identifiable {
    let id = UUID()
    let entries: [GoogleExport.Entry]
}

enum QRPicture {
    static func make(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let scaled = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)) else { return nil }
        return CIContext().createCGImage(scaled, from: scaled.extent).map { UIImage(cgImage: $0) }
    }

    static func read(_ data: Data) async -> [String] {
        await Task.detached {
            let request = VNDetectBarcodesRequest()
            #if targetEnvironment(simulator)
            // The simulator has no engine for the newer ones.
            request.revision = VNDetectBarcodesRequestRevision1
            #endif
            request.symbologies = [.qr]
            try? VNImageRequestHandler(data: data).perform([request])
            return request.results?.compactMap(\.payloadStringValue) ?? []
        }.value
    }
}

/// The accounts of a Google Authenticator export; the ticked ones become logins.
struct ImportView: View {
    let entries: [GoogleExport.Entry]
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: Set<Int> = []
    @State private var saved: Set<Int> = []
    @State private var known: Set<Int> = []
    @State private var busy = false
    @State private var error: Failure?

    private var open: [Int] { entries.indices.filter { entries[$0].totp != nil && !saved.contains($0) } }

    var body: some View {
        NavigationStack {
            List {
                if let error { Section { FailureCard(failure: error).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) } }
                Section {
                    ForEach(entries.indices, id: \.self) { row($0) }
                } footer: { Text("After the import, check a code or two before you delete them from Google Authenticator.") }
            }
            .listStyle(.insetGrouped).page()
            .spokenTitle("Import codes").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button(chosen.count == open.count ? "Select none" : "Select all") { chosen = chosen.count == open.count ? [] : Set(open) }
                        .disabled(open.isEmpty)
                }
            }
            .safeAreaInset(edge: .bottom) {
                PrimaryButton(title: "Import \(chosen.count)", busy: busy) { Task { await save() } }
                    .disabled(chosen.isEmpty).padding(16)
            }
            .disabled(busy)
        }
        .interactiveDismissDisabled()
        .onAppear {
            guard chosen.isEmpty, saved.isEmpty else { return }
            let secrets = Set(model.items.compactMap { $0.totp?.secret })
            known = Set(entries.indices.filter { entries[$0].totp.map { secrets.contains($0.secret) } ?? false })
            chosen = Set(open).subtracting(known)
        }
    }

    private func row(_ i: Int) -> some View {
        let entry = entries[i], on = chosen.contains(i)
        return Button { if on { chosen.remove(i) } else { chosen.insert(i) } } label: {
            HStack(spacing: 12) {
                Monogram(name: title(entry))
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title(entry)).foregroundStyle(.primary).lineLimit(1)
                    Group {
                        if entry.totp == nil { Text("Counter-based or MD5 code: not supported") }
                        else if saved.contains(i) { Text("Imported") }
                        else if known.contains(i) { Text("Already in keyward") }
                        else if entry.issuer != nil, !entry.account.isEmpty { Text(verbatim: entry.account) }
                    }
                    .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                if open.contains(i) {
                    Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.title3)
                        .foregroundStyle(on ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.tertiary))
                }
            }
            .frame(minHeight: 44).contentShape(.rect)
        }
        .buttonStyle(Press()).disabled(!open.contains(i)).accessibilityAddTraits(on ? .isSelected : [])
    }

    private func title(_ entry: GoogleExport.Entry) -> String {
        [entry.issuer, entry.account].compactMap { $0 }.first { !$0.isEmpty } ?? String(spoken: "One-time code")
    }

    /// One by one: after a failure the saved ones stay saved and are not offered again.
    private func save() async {
        busy = true
        error = nil
        defer { busy = false }
        for i in chosen.sorted() {
            var draft = ItemDraft(new: .login)
            draft.name = title(entries[i])
            draft.values = ["username": entries[i].account, "totp": entries[i].address ?? ""]
            do { try await model.write { [draft] in _ = try await $0.save(draft) } } catch {
                self.error = Failure(error)
                return
            }
            chosen.remove(i)
            saved.insert(i)
        }
        dismiss()
    }
}
