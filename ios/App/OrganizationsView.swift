import KeywardKit
import SwiftUI

/// The organizations of the account: here they are made and deleted.
struct OrganizationsView: View {
    @Environment(AppModel.self) private var model
    @State private var creating = false
    @State private var joining = false
    @State private var deleting: Snapshot.Named?

    var body: some View {
        let organizations = model.snapshot?.organizations ?? []
        Panels {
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
                        if organization.isOwned { Button("Delete", image: .trash) { deleting = organization }.tint(Theme.danger) }
                    }
                }
                Button { creating = true } label: { Label("New organization", image: "plus") }
                if model.vault?.invitations == .link, !model.decoyIsOpen { Button { joining = true } label: { Label("Join by invitation", image: "envelope.open") } }
            } footer: { Text("An organization keeps items apart from the personal ones, to share them with others.") }
        }
        .listSectionSpacing(.compact)
        .page().spokenTitle("Organizations").navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $creating) { NewOrganization() }
        .sheet(isPresented: $joining) { JoinView() }
        .sheet(item: $deleting) { DeleteOrganization(organization: $0) }
    }
}

struct ContentCount: View {
    let organization: Snapshot.Named
    @Environment(AppModel.self) private var model

    var body: some View {
        let inside = model.contents(of: organization)
        row("Items", "key", inside.items)
        row("Passkeys", "person.badge.key", inside.passkeys) { $0.passkeys.count }
        row("Files", "paperclip", inside.files) { $0.attachments.count }
    }

    @ViewBuilder private func row(_ title: LocalizedStringKey, _ icon: String, _ count: Int, held: ((Item) -> Int)? = nil) -> some View {
        let line = LabeledContent { Text(count, format: .number) } label: { Label(title, image: icon) }
        if count == 0 { line } else {
            NavigationLink { OrganizationItems(organization: organization, title: title, held: held) } label: { line }
        }
    }
}

/// What the count is made of, so the trash too.
private struct OrganizationItems: View {
    let organization: Snapshot.Named
    let title: LocalizedStringKey
    /// How many passkeys or files an item has. Nil: every item is listed, without a number.
    let held: ((Item) -> Int)?
    @Environment(AppModel.self) private var model
    @State private var query = ""

    var body: some View {
        let items = model.snapshot?.items.filter { $0.organizationID == organization.id && held?($0) != 0 && (query.isEmpty || $0.matches(query)) } ?? []
        let trashed = items.filter(\.isTrashed)
        Panels {
            Section { ForEach(items.filter { !$0.isTrashed }) { row($0) } }
            if !trashed.isEmpty { Section { ForEach(trashed) { row($0) } } header: { Text("In the trash") } }
        }
        .overlay { if items.isEmpty { ContentUnavailableView("Nothing here", image: "tray") } }
        .page().navigationTitle(Text(title)).navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Name, login or site")
        .refreshable { await model.sync() }
    }

    private func row(_ item: Item) -> some View { ItemRowLink(item: item).badge(held?(item) ?? 0) }
}

/// Only where there is something to move and somewhere to move it.
struct MoveItemsLink: View {
    let organization: Snapshot.Named
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.destinations.contains(where: { $0.collection?.organizationID != organization.id }), model.movable(from: organization).isEmpty == false {
            NavigationLink { MoveItemsView(organization: organization) } label: {
                Label("Move items to another vault", image: "arrow.right.arrow.left").foregroundStyle(Theme.accent)
            }
        }
    }
}

private extension AppModel {
    /// The trash too: it is lost with the organization as well.
    func movable(from organization: Snapshot.Named) -> [Item] {
        let own = snapshot?.items.filter { $0.organizationID == organization.id && $0.canEdit } ?? []
        return own.filter { !$0.isTrashed } + own.filter(\.isTrashed)
    }
}

private struct MoveItemsView: View {
    let organization: Snapshot.Named
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: Set<String> = []
    @State private var target = ""
    @State private var busy = false
    @State private var failure: Failure?
    @State private var refusal = 0

    var body: some View {
        let items = model.movable(from: organization), places = model.destinations.filter { $0.collection?.organizationID != organization.id }
        Panels {
            Section {
                Picker("Where to", selection: $target) {
                    ForEach(places) { Text(verbatim: $0.name).tag($0.id) }
                }
                .disabled(busy)
            } footer: {
                if target.isEmpty { Text("The other members will no longer see these items.") } else { Text("Everyone with access to that vault will see these items.") }
            }
            if let failure {
                Section { FailureCard(failure: failure).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
            }
            Section {
                ForEach(items) { item in
                    Button { if chosen.remove(item.id) == nil { chosen.insert(item.id) } } label: { row(item) }
                        .buttonStyle(Press()).accessibilityAddTraits(chosen.contains(item.id) ? .isSelected : []).disabled(busy)
                }
            } header: {
                Button(chosen.count == items.count ? "Select none" : "Select all") { chosen = chosen.count == items.count ? [] : Set(items.map(\.id)) }.disabled(busy)
            }
        }
        .listSectionSpacing(.compact)
        .page().spokenTitle("Move items").navigationBarTitleDisplayMode(.inline).navigationBarBackButtonHidden(busy).refused(refusal)
        .interactiveDismissDisabled(busy)
        .safeAreaInset(edge: .bottom) {
            PrimaryButton(title: "Move: \(chosen.count)", icon: "arrow.right", busy: busy) { move(items.map(\.id).filter(chosen.contains), places.first { $0.id == target }) }
                .disabled(chosen.isEmpty).padding(.horizontal, 16).padding(.bottom, 8)
        }
        .onAppear { chosen = Set(items.map(\.id)) }
    }

    private func row(_ item: Item) -> some View {
        HStack(spacing: 12) {
            Image(decorative: chosen.contains(item.id) ? "checkmark.circle.fill" : "circle").foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: item.name).foregroundStyle(.primary).lineLimit(1)
                if item.isTrashed { Text("In the trash").font(.footnote).foregroundStyle(.secondary) }
                else if !item.subtitle.isEmpty { Text(verbatim: item.subtitle).font(.footnote).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 0)
        }
        .contentShape(.rect).accessibilityAddTraits(chosen.contains(item.id) ? .isSelected : [])
    }

    private func move(_ ids: [String], _ place: Destination?) {
        guard let place, !busy else { return }
        busy = true; failure = nil
        Task {
            do { try await model.moveItems(ids, to: place.collection); dismiss() } catch {
                failure = Failure(error); refusal += 1
                chosen.formIntersection(model.movable(from: organization).map(\.id))
            }
            busy = false
        }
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
            Panels {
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
            Panels {
                Section {
                    VStack(spacing: 8) {
                        Monogram(name: organization.name, size: 56)
                        Text(verbatim: organization.name).font(.title3.weight(.semibold)).multilineTextAlignment(.center)
                        Text("Everything in it is deleted for all its members, past the trash. This cannot be undone.")
                            .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity).listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                }
                Section {
                    ContentCount(organization: organization)
                    MoveItemsLink(organization: organization)
                } header: { Text("Will be lost") }
                Section {
                    SecureField("Master password", text: $password).textContentType(.password).disabled(busy)
                    if asksCode { TextField("Two-step code", text: $code).textContentType(.oneTimeCode).keyboardType(.numberPad).disabled(busy) }
                }
                if let failure {
                    Section { FailureCard(failure: failure).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
                }
                Section {
                    PrimaryButton(title: "Delete for good", icon: "trash", busy: busy, destructive: true, action: delete)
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
