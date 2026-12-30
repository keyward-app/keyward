import KeywardKit
import SwiftUI

struct EditorView: View {
    @State var draft: ItemDraft
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var making: Task<Void, Never>?
    @State private var error: Failure?
    @State private var scanning = false
    @State private var generating = false

    var body: some View {
        NavigationStack {
            Panels(form: true) {
                if draft.original == nil, let organization { Section { destination(organization) } }
                Section {
                    Field(title: "Name", text: $draft.name, boxed: false)
                    if draft.kind != .sshKey { ForEach(names.filter { !["password", "totp"].contains($0) }, id: \.self) { input($0, clears: true) } }
                }
                if draft.kind == .sshKey { SSHKeySections(draft: $draft, error: $error, making: $making) }
                if names.contains("password") {
                    Section {
                        input("password")
                        link("Generate a password", "wand.and.stars") { generating = true }
                        if draft.values["password"]?.isEmpty == false { removal("Remove the password") { draft.values["password"] = "" } }
                        if history > 0 { removal("Clear the password history") { draft.forgetsHistory = true } }
                    }
                }
                if names.contains("totp") {
                    Section {
                        input("totp")
                        link("Scan a QR code", "qrcode.viewfinder") { scanning = true }
                        if draft.values["totp"]?.isEmpty == false { removal("Remove the one-time code") { draft.values["totp"] = "" } }
                    }
                }
                if draft.original?.hasPasskey == true { passkeys }
                if draft.kind == .note { Section { Field(title: "Note", text: $draft.notes, boxed: false) } }
                Section {
                    if draft.kind == .login { more("Sites", "globe", draft.sites.count) { sites } }
                    if draft.kind != .note { more("Notes", "doc.text", draft.notes.isEmpty ? 0 : 1) { Section { Field(title: "Note", text: $draft.notes, boxed: false) } } }
                    if let item {
                        NavigationLink { AttachmentsScreen(item: item) { $0() } } label: {
                            HStack {
                                Label("Attachments", image: "paperclip")
                                Spacer()
                                if !item.attachments.isEmpty { Text(item.attachments.count, format: .number).foregroundStyle(.secondary) }
                            }
                        }
                    }
                    more("Fields", "list.bullet.rectangle", draft.fields.count { $0.kind != .linked }) { extras }
                    more("Options", "slider.horizontal.3", 0) { options }
                }
            }
            .page().scrollDismissesKeyboard(.interactively)
            // Pinned: at the top of the form it was out of sight for a person who had scrolled.
            .safeAreaInset(edge: .top) { if let error { FailureCard(failure: error).padding(.horizontal) } }
            .spokenTitle(draft.original == nil ? "New item" : "Edit").navigationBarTitleDisplayMode(.inline)
            .bar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if busy { ProgressView() } else { Button("Save", action: save).disabled(making != nil || draft.name.isEmpty || draft.kind == .sshKey && draft.original == nil && draft.values["privateKey"]?.isEmpty != false) }
                }
            }
            .sheet(isPresented: $scanning) { ScannerView { draft.values["totp"] = $0 } }
            .sheet(isPresented: $generating) { NavigationStack { GeneratorView { draft.values["password"] = $0 } } }
        }
        .interactiveDismissDisabled()
        .onDisappear { making?.cancel(); making = nil }
    }

    private func more(_ title: LocalizedStringKey, _ icon: String, _ count: Int, @ViewBuilder _ form: @escaping () -> some View) -> some View {
        NavigationLink {
            Panels(form: true) { form() }
                .page().scrollDismissesKeyboard(.interactively).barTitle(title).navigationBarTitleDisplayMode(.inline)
        } label: {
            HStack {
                Label(title, image: icon)
                Spacer()
                if count > 0 { Text(count, format: .number).foregroundStyle(.secondary) }
            }
        }
    }

    /// As the server has it now: files are added and deleted at once, not with the form.
    private var item: Item? { draft.original.flatMap { original in model.snapshot?.items.first { $0.id == original.id } } }

    private var history: Int { draft.forgetsHistory ? 0 : draft.original?.passwordHistory.count ?? 0 }

    private func input(_ name: String, clears: Bool = false) -> some View {
        Field(title: fieldTitle(name), text: value(name), secret: ItemKind.secretFields.contains(name),
              mono: ["password", "totp", "number", "code"].contains(name), keyboard: keyboard(name), boxed: false, clears: clears)
    }

    private var passkeys: some View {
        let left = (draft.original?.passkeys ?? []).filter { !draft.removedPasskeys.contains($0.credentialID) }
            .sorted { ($0.rpID, $0.credentialID) < ($1.rpID, $1.credentialID) }
        return Section {
            ForEach(left, id: \.credentialID) { passkey in
                removable { draft.removedPasskeys.insert(passkey.credentialID) } field: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: passkey.rpID)
                        if let user = passkey.userName, !user.isEmpty { Text(verbatim: user).font(.kwSmall).foregroundStyle(.secondary) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if left.count > 1 { removal("Delete all passkeys") { draft.removedPasskeys.formUnion(left.map(\.credentialID)) } }
        } header: { Text("Passkeys") } footer: {
            if !draft.removedPasskeys.isEmpty { Text("After saving you will not be able to sign in with the deleted passkeys. This cannot be undone.") }
        }
    }

    private func removal(_ title: LocalizedStringKey, _ action: @escaping () -> Void) -> some View {
        Button(role: .destructive, action: action) { Label(title, image: "trash").foregroundStyle(Theme.rose) }
    }

    private var organization: Snapshot.Named? { model.snapshot?.organizations.first { $0.id == draft.organizationID } }

    /// Everyone in the organization's collection will see the item: said before it is saved.
    private func destination(_ organization: Snapshot.Named) -> some View {
        Picker(selection: Binding { draft.collectionIDs.first } set: {
            draft.collectionIDs = [$0].compactMap { $0 }
            draft.folderID = nil
        }) {
            ForEach(model.snapshot?.writableCollections(of: organization.id) ?? []) { Text(verbatim: $0.name).tag(Optional($0.id)) }
        } label: { Label { Text(verbatim: organization.name) } icon: { Image(decorative: "building.2") } }
    }

    private var sites: some View {
        Section {
            ForEach(draft.sites.indices, id: \.self) { i in
                removable { draft.sites.remove(at: i) } field: { Field(title: "Site", text: site(i, \.text), mono: true, keyboard: .URL, boxed: false) }
                if model.account?.server.kind == .bitwarden {
                    Picker("Suggest", selection: site(i, \.match)) {
                        Text("By default").tag(Int?.none)
                        ForEach(SiteRule.allCases, id: \.self) { Text($0.title).tag(Optional($0.rawValue)) }
                    }
                    .font(.kwSmall)
                }
            }
            link("Add a site", "plus") { draft.sites.append("") }
        }
    }

    private var extras: some View {
        Section {
            ForEach(draft.fields.indices, id: \.self) { i in
                if draft.fields[i].kind != .linked { custom(i) }
            }
            Menu {
                Button("Text") { draft.fields.append(CustomField(kind: .text, name: "", value: "")) }
                Button("Hidden") { draft.fields.append(CustomField(kind: .hidden, name: "", value: "")) }
                Button("Checkbox") { draft.fields.append(CustomField(kind: .boolean, name: "", value: "false")) }
            } label: { Label("Add a field", image: "plus").frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect) }
        }
    }

    private var options: some View {
        Section {
            if let folders = model.snapshot?.folders(for: draft), !folders.isEmpty {
                Picker("Folder", selection: $draft.folderID) {
                    Text("No folder").tag(String?.none)
                    ForEach(folders) { Text(verbatim: $0.name).tag(Optional($0.id)) }
                }
            }
            Toggle("Favorite", isOn: $draft.favorite)
            Toggle("Ask for the master password", isOn: $draft.reprompt)
        }
    }

    private var names: [String] {
        draft.kind.fieldNames.filter { $0 != "password" && $0 != "totp" || draft.original?.canViewPassword ?? true }
    }

    private func value(_ name: String) -> Binding<String> {
        Binding { draft.values[name] ?? "" } set: { draft.values[name] = $0 }
    }

    /// A row may be drawn once more after its removal.
    private func site<T>(_ i: Int, _ path: WritableKeyPath<SavedSite, T>) -> Binding<T> {
        Binding { (draft.sites.indices.contains(i) ? draft.sites[i] : "")[keyPath: path] }
            set: { if draft.sites.indices.contains(i) { draft.sites[i][keyPath: path] = $0 } }
    }

    private func field(_ i: Int, _ path: WritableKeyPath<CustomField, String>) -> Binding<String> {
        Binding { draft.fields.indices.contains(i) ? draft.fields[i][keyPath: path] : "" }
            set: { if draft.fields.indices.contains(i) { draft.fields[i][keyPath: path] = $0 } }
    }

    private func keyboard(_ name: String) -> UIKeyboardType {
        switch name {
        case "number", "code", "expMonth", "expYear": .numberPad
        case "phone": .phonePad
        case "email", "username": .emailAddress
        default: .default
        }
    }

    @ViewBuilder private func custom(_ i: Int) -> some View {
        removable { draft.fields.remove(at: i) } field: {
            VStack(spacing: 12) {
                Field(title: "Field name", text: field(i, \.name), boxed: false)
                if draft.fields.indices.contains(i), draft.fields[i].kind == .boolean {
                    Toggle("Value", isOn: Binding { field(i, \.value).wrappedValue == "true" } set: { field(i, \.value).wrappedValue = $0 ? "true" : "false" })
                        .frame(minHeight: 44)
                } else {
                    Field(title: "Value", text: field(i, \.value), secret: draft.fields.indices.contains(i) && draft.fields[i].kind == .hidden, boxed: false)
                }
            }
        }
    }

    private func removable(_ remove: @escaping () -> Void, @ViewBuilder field: () -> some View) -> some View {
        HStack(spacing: 0) {
            field()
            Button(action: remove) { Image(decorative: "minus.circle").foregroundStyle(.secondary).frame(width: 44, height: 44) }
                .buttonStyle(.plain).accessibilityLabel(Text("Remove"))
        }
    }

    private func link(_ title: LocalizedStringKey, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, image: icon) }
    }

    private func save() {
        busy = true
        error = nil
        Task {
            do { try await model.write { try await $0.save(draft) }; dismiss() } catch { self.error = Failure(error) }
            busy = false
        }
    }
}

private extension SiteRule {
    var title: LocalizedStringKey {
        switch self {
        case .domain: "On the domain"
        case .host: "On exactly this host"
        case .startsWith: "When the address starts so"
        case .exact: "On exactly this address"
        case .regularExpression: "By a regular expression"
        case .never: "Never"
        }
    }
}
