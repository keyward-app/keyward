import KeywardKit
import SwiftUI

struct EditorView: View {
    @State var draft: ItemDraft
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var error: Failure?
    @State private var scanning = false
    @State private var generating = false

    var body: some View {
        NavigationStack {
            Form {
                if let error { Section { FailureCard(failure: error).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) } }
                if draft.original == nil, let organization { Section { destination(organization) } }
                Section {
                    Field(title: "Name", text: $draft.name, boxed: false)
                    ForEach(names, id: \.self) { name in
                        Field(title: fieldTitle(name), text: value(name), secret: ItemKind.secretFields.contains(name),
                              mono: ["password", "totp", "number", "code", "privateKey", "publicKey"].contains(name), keyboard: keyboard(name), boxed: false)
                        if name == "password" { link("Generate a password", "wand.and.stars") { generating = true } }
                        if name == "totp" { link("Scan a QR code", "qrcode.viewfinder") { scanning = true } }
                    }
                }
                if draft.kind == .note { Section { Field(title: "Note", text: $draft.notes, boxed: false) } }
                Section {
                    if draft.kind == .login { more("Sites", "globe", draft.sites.count) { sites } }
                    if draft.kind != .note { more("Notes", "doc.text", draft.notes.isEmpty ? 0 : 1) { Section { Field(title: "Note", text: $draft.notes, boxed: false) } } }
                    more("Fields", "list.bullet.rectangle", draft.fields.count { $0.kind != .linked }) { extras }
                    more("Options", "slider.horizontal.3", 0) { options }
                }
            }
            .page().scrollDismissesKeyboard(.interactively)
            .spokenTitle(draft.original == nil ? "New item" : "Edit").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if busy { ProgressView() } else { Button("Save", action: save).disabled(draft.name.isEmpty) }
                }
            }
            .sheet(isPresented: $scanning) { ScannerView { draft.values["totp"] = $0 } }
            .sheet(isPresented: $generating) { NavigationStack { GeneratorView { draft.values["password"] = $0 } } }
        }
        .interactiveDismissDisabled()
    }

    private func more(_ title: LocalizedStringKey, _ icon: String, _ count: Int, @ViewBuilder _ form: @escaping () -> some View) -> some View {
        NavigationLink {
            Form { form() }
                .page().scrollDismissesKeyboard(.interactively).navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        } label: {
            HStack {
                Label(title, systemImage: icon)
                Spacer()
                if count > 0 { Text(count, format: .number).foregroundStyle(.secondary) }
            }
        }
    }

    private var organization: Snapshot.Named? { model.snapshot?.organizations.first { $0.id == draft.organizationID } }

    /// Everyone in the organization's collection will see the item: said before it is saved.
    private func destination(_ organization: Snapshot.Named) -> some View {
        Picker(selection: Binding { draft.collectionIDs.first } set: {
            draft.collectionIDs = [$0].compactMap { $0 }
            draft.folderID = nil
        }) {
            ForEach(model.snapshot?.writableCollections(of: organization.id) ?? []) { Text(verbatim: $0.name).tag(Optional($0.id)) }
        } label: { Label { Text(verbatim: organization.name) } icon: { Image(systemName: "building.2") } }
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
                    .font(.footnote)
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
            } label: { Label("Add a field", systemImage: "plus").frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect) }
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
            Button(action: remove) { Image(systemName: "minus.circle").foregroundStyle(.secondary).frame(width: 44, height: 44) }
                .buttonStyle(.plain).accessibilityLabel(Text("Remove"))
        }
    }

    private func link(_ title: LocalizedStringKey, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: icon) }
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
