import KeywardKit
import SwiftUI

/// The organizations of the account: here they are made and deleted.
struct OrganizationsView: View {
    @Environment(AppModel.self) private var model
    @State private var creating = false
    @State private var deleting: Snapshot.Named?

    var body: some View {
        let organizations = model.snapshot?.organizations ?? []
        List {
            Section {
                ForEach(organizations) { organization in
                    NavigationLink { OrganizationView(id: organization.id, deleting: $deleting) } label: {
                        HStack(spacing: 12) {
                            Monogram(name: organization.name)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: organization.name).lineLimit(1)
                                Text("Items: \(model.contents(of: organization).items)").font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .swipeActions(allowsFullSwipe: false) {
                        if organization.isOwned { Button("Delete", systemImage: "trash") { deleting = organization }.tint(.red) }
                    }
                }
                Button { creating = true } label: { Label("New organization", systemImage: "plus") }
            } footer: { Text("An organization keeps items apart from the personal ones, to share them with others.") }
        }
        .listSectionSpacing(.compact)
        .page().spokenTitle("Organizations").navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $creating) { NewOrganization() }
        .sheet(item: $deleting) { DeleteOrganization(organization: $0) }
    }
}

private struct OrganizationView: View {
    let id: String
    @Binding var deleting: Snapshot.Named?
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let organization = model.snapshot?.organizations.first { $0.id == id }
        List {
            if let organization {
                Section {
                    VStack(spacing: 8) {
                        Monogram(name: organization.name, size: 72)
                        Text(verbatim: organization.name).font(.title3.weight(.semibold)).multilineTextAlignment(.center)
                        if organization.isOwned { Text("You are the owner").font(.subheadline).foregroundStyle(.secondary) }
                    }
                    .frame(maxWidth: .infinity).listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                }
                Section { ContentCount(organization: organization) }
                Section {
                    if organization.isOwned {
                        Button(role: .destructive) { deleting = organization } label: { Label("Delete the organization", systemImage: "trash").foregroundStyle(.red) }
                    }
                } footer: { if !organization.isOwned { Text("Only its owner can delete it.") } }
            }
        }
        .listSectionSpacing(.compact)
        .page().spokenTitle("Organization").navigationBarTitleDisplayMode(.inline)
        .onChange(of: organization == nil) { _, gone in if gone { dismiss() } }
    }
}

private struct ContentCount: View {
    let organization: Snapshot.Named
    @Environment(AppModel.self) private var model

    var body: some View {
        let inside = model.contents(of: organization)
        LabeledContent { Text(inside.items, format: .number) } label: { Label("Items", systemImage: "key") }
        LabeledContent { Text(inside.passkeys, format: .number) } label: { Label("Passkeys", systemImage: "person.badge.key") }
        LabeledContent { Text(inside.files, format: .number) } label: { Label("Files", systemImage: "paperclip") }
    }
}

private struct NewOrganization: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var busy = false
    @State private var failure: Failure?
    @State private var refusal = 0
    @FocusState private var typing: Bool

    private var typed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Name", text: $name).focused($typing).submitLabel(.done).onSubmit { create() }.disabled(busy)
                } footer: {
                    if model.account?.server.kind == .bitwarden { Text("The server sees this name. The items inside are encrypted.") }
                }
                if let failure {
                    Section { FailureCard(failure: failure).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
                }
                Section {
                    PrimaryButton(title: "Create", busy: busy, action: create)
                        .listRowInsets(EdgeInsets()).listRowBackground(Color.clear).disabled(typed.isEmpty)
                }
            }
            .listSectionSpacing(.compact)
            .page().spokenTitle("New organization").navigationBarTitleDisplayMode(.inline).refused(refusal)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy) } }
            .onAppear { typing = true }
        }
        .interactiveDismissDisabled(busy)
    }

    private func create() {
        guard !typed.isEmpty, !busy else { return }
        busy = true; failure = nil
        Task {
            do { try await model.createOrganization(typed); dismiss() } catch { failure = Failure(error); refusal += 1 }
            busy = false
        }
    }
}

/// Nothing of it goes to the trash, so what is lost is counted before the password is asked.
private struct DeleteOrganization: View {
    let organization: Snapshot.Named
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var code = ""
    @State private var asksCode = false
    @State private var busy = false
    @State private var failure: Failure?
    @State private var refusal = 0

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(spacing: 8) {
                        Monogram(name: organization.name, size: 56)
                        Text(verbatim: organization.name).font(.title3.weight(.semibold)).multilineTextAlignment(.center)
                        Text("Everything in it is deleted for all its members, past the trash. This cannot be undone.")
                            .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity).listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                }
                Section("Will be lost") { ContentCount(organization: organization) }
                Section {
                    SecureField("Master password", text: $password).textContentType(.password).disabled(busy)
                    if asksCode { TextField("Two-step code", text: $code).textContentType(.oneTimeCode).keyboardType(.numberPad).disabled(busy) }
                }
                if let failure {
                    Section { FailureCard(failure: failure).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
                }
                Section {
                    PrimaryButton(title: "Delete for good", icon: "trash", busy: busy, action: delete).tint(.red)
                        .listRowInsets(EdgeInsets()).listRowBackground(Color.clear).disabled(password.isEmpty || asksCode && code.isEmpty)
                }
            }
            .listSectionSpacing(.compact)
            .page().spokenTitle("Delete the organization").navigationBarTitleDisplayMode(.inline).refused(refusal)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy) } }
        }
        .interactiveDismissDisabled(busy)
    }

    private func delete() {
        busy = true; failure = nil
        Task {
            do {
                try await model.write { try await $0.deleteOrganization(organization.id, password: password, code: code.isEmpty ? nil : code) }
                dismiss()
            } catch APIError.badTwoFactor where !asksCode { withAnimation { asksCode = true } } catch { failure = Failure(error); refusal += 1 }
            busy = false
        }
    }
}
