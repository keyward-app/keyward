import KeywardKit
import SwiftUI

struct ItemView: View {
    let id: String
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var editing = false
    @State private var deleting = false
    @State private var confirmed = false
    @State private var asking: (() -> Void)?
    @State private var password = ""
    @State private var detailed = false
    @State private var tint: Color?

    private var item: Item? { model.snapshot?.items.first { $0.id == id } }

    var body: some View {
        Group {
            if let item { content(item) } else {
                ContentUnavailableView("This item is gone", systemImage: "questionmark.square").task {
                    // Going back is lost while the "Delete forever" question is still closing.
                    try? await Task.sleep(for: .milliseconds(600))
                    dismiss()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .page().navigationBarTitleDisplayMode(.inline)
        .onAppear { model.noteOpened(id) }
        .toolbar { if let item { actions(item) } }
        .sheet(isPresented: $editing) { if let item { EditorView(draft: ItemDraft(editing: item)) } }
        .alert("Master password", isPresented: Binding { asking != nil } set: { if !$0 { asking = nil } }) {
            SecureField("Master password", text: $password)
            Button("Continue") {
                let next = asking, typed = password
                password = ""
                Task {
                    do { try await model.vault?.check(password: typed); confirmed = true; next?() } catch { model.problem = describe(error) }
                }
            }
            Button("Cancel", role: .cancel) { password = "" }
        } message: { Text("This item asks for the password again.") }
        .confirmationDialog("Delete forever? This cannot be undone.", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete forever", role: .destructive) { run { try await $0.deleteForever(id) } }
        }
    }

    /// Every way to a secret of a guarded item passes here.
    private func guarded(_ item: Item, _ work: @escaping () -> Void) {
        if item.needsReprompt, !confirmed { asking = work } else { work() }
    }

    private func run(_ work: @escaping (Vault) async throws -> Void) {
        Task {
            do { try await model.write(work); dismiss() } catch { model.problem = describe(error) }
        }
    }

    @ToolbarContentBuilder private func actions(_ item: Item) -> some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if item.isTrashed {
                Button("Restore") { run { try await $0.restore(id) } }
                Button { deleting = true } label: { Image(systemName: "trash") }.accessibilityLabel(Text("Delete forever"))
            } else if item.canEdit {
                Button { guarded(item) { editing = true } } label: { Image(systemName: "pencil") }.accessibilityLabel(Text("Edit"))
                Menu {
                    Button("Move to trash", systemImage: "trash", role: .destructive) { run { try await $0.trash(id) } }
                } label: { Image(systemName: "ellipsis") }
                .accessibilityLabel(Text("More"))
            }
        }
    }

    private func content(_ item: Item) -> some View {
        let names = item.kind.fieldNames.filter { $0 != "totp" && item.value($0)?.isEmpty == false }
        let extra = names.count > Self.shownFields || !item.uris.isEmpty || !item.passkeys.isEmpty || !item.fields.isEmpty
            || item.kind != .note && item.notes?.isEmpty == false || !item.passwordHistory.isEmpty
        return VStack(spacing: 20) {
            VStack(spacing: 10) {
                ItemIcon(item: item, size: 84, tint: $tint)
                Text(verbatim: item.name).font(.title.weight(.bold)).multilineTextAlignment(.center)
                Text(owner(item)).font(.subheadline).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .background {
                (tint ?? (item.kind == .login ? Monogram.color(item.label.title) : item.kind.color)).opacity(0.2)
                    .padding(.horizontal, -16).padding(.top, -800).padding(.bottom, -52)
            }
            if item.kind == .login { quick(item) }
            if !names.isEmpty || item.hasTOTP {
                Card {
                    ForEach(names.prefix(Self.shownFields), id: \.self) { name in
                        ValueRow(title: Text(fieldTitle(name)), secret: ItemKind.secretFields.contains(name),
                                 visible: name != "password" || item.canViewPassword, value: item.value(name) ?? "") { guarded(item, $0) }
                    }
                    if item.hasTOTP { code(item) }
                }
            }
            if item.kind == .note, let notes = item.notes, !notes.isEmpty {
                Card { ValueRow(title: Text("Note"), secret: item.needsReprompt, value: notes) { guarded(item, $0) } }
            }
            if !item.attachments.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Attachments").font(.footnote).foregroundStyle(.secondary).padding(.leading, 4)
                    AttachmentsCard(item: item) { guarded(item, $0) }
                }
            }
            Spacer(minLength: 0)
            if extra {
                Button { guarded(item) { detailed = true } } label: {
                    HStack { Text("Details"); Spacer(); Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary) }
                        .padding(.horizontal, 18).frame(minHeight: 54).contentShape(.rect).card()
                }
                .buttonStyle(Press()).foregroundStyle(.primary)
            }
        }
        .padding(16).fitted()
        .navigationDestination(isPresented: $detailed) { ItemDetails(item: item, names: Array(names.dropFirst(Self.shownFields))) }
    }

    private static let shownFields = 5

    private func quick(_ item: Item) -> some View {
        HStack(spacing: 12) {
            if !item.subtitle.isEmpty { action("Username", "person.fill") { Shared.copy(item.subtitle) } }
            if item.canViewPassword, let password = item.value("password") { action("Password", "key.fill") { guarded(item) { Shared.copy(password) } } }
            if let totp = item.totp { action("Code", "clock.fill") { guarded(item) { Shared.copy(totp.code()) } } }
        }
    }

    private func action(_ title: LocalizedStringKey, _ icon: String, _ work: @escaping () -> Void) -> some View {
        Button(action: work) {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.title3).foregroundStyle(Theme.accent).frame(height: 24)
                Text(title).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 54)
        }
        .glassButton().foregroundStyle(.primary).accessibilityHint(Text("Copies the value"))
    }

    private func code(_ item: Item) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("One-time code").font(.footnote).foregroundStyle(.secondary)
            if item.needsReprompt, !confirmed {
                Button("Show") { guarded(item) {} }.frame(minHeight: 44)
            } else if let totp = item.totp { CodeLine(totp: totp) } else {
                ErrorLine(text: String(spoken: "This is not a one-time code secret. Compare it with the site, or clear the field."))
                if let stored = item.value("totp") { ValueRow(title: Text("What is stored"), secret: true, value: stored) { guarded(item, $0) } }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func owner(_ item: Item) -> String {
        model.snapshot?.organizations.first { $0.id == item.organizationID }?.name ?? String(spoken: "Personal")
    }
}

/// Everything past the first screen. A guarded item was confirmed before this opens.
struct ItemDetails: View {
    let item: Item
    let names: [String]

    var body: some View {
        let fields = item.fields.filter { $0.kind != .linked }
        List {
            Group {
                if !names.isEmpty {
                    Section {
                        ForEach(names, id: \.self) { name in
                            ValueRow(title: Text(fieldTitle(name)), secret: ItemKind.secretFields.contains(name), value: item.value(name) ?? "") { $0() }
                        }
                    }
                }
                if !item.uris.isEmpty {
                    Section("Sites") {
                        ForEach(Array(item.uris.enumerated()), id: \.offset) { _, uri in
                            ValueRow(title: Text("Address"), value: uri, link: Self.link(uri)) { $0() }
                        }
                    }
                }
                if !item.passkeys.isEmpty {
                    Section("Passkeys") {
                        ForEach(item.passkeys, id: \.credentialID) { passkey in
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: passkey.rpID)
                                    Text(verbatim: passkey.userName ?? "").font(.footnote).foregroundStyle(.secondary)
                                }
                            } icon: { Image(systemName: "person.badge.key") }
                        }
                    }
                }
                if !fields.isEmpty {
                    Section("Fields") {
                        ForEach(Array(fields.enumerated()), id: \.offset) { _, field in
                            ValueRow(title: Text(verbatim: field.name), secret: field.kind == .hidden, value: field.value) { $0() }
                        }
                    }
                }
                if item.kind != .note, let notes = item.notes, !notes.isEmpty {
                    Section("Notes") { ValueRow(title: Text("Note"), value: notes) { $0() } }
                }
                if !item.passwordHistory.isEmpty, item.canViewPassword {
                    Section { NavigationLink("Password history: \(item.passwordHistory.count)") { history } }
                }
            }
        }
        .page().spokenTitle("Details").navigationBarTitleDisplayMode(.inline)
    }

    private var history: some View {
        List {
            ForEach(Array(item.passwordHistory.enumerated()), id: \.offset) { _, entry in
                ValueRow(title: Text(verbatim: String(entry.date.prefix(10))), secret: true, value: entry.password) { $0() }
            }
        }
        .page().spokenTitle("Password history")
    }

    /// Only web addresses open: a stored one must not launch another scheme.
    private static func link(_ uri: String) -> URL? {
        guard let url = URL(string: uri.contains("://") ? uri : "https://" + uri), ["http", "https"].contains(url.scheme) else { return nil }
        return url
    }
}

struct ValueRow: View {
    let title: Text
    var secret = false
    var visible = true
    let value: String
    var link: URL?
    let allow: (@escaping () -> Void) -> Void
    @State private var shown = false
    @Environment(\.isSceneCaptured) private var captured

    var body: some View {
        HStack(spacing: 0) {
            Button { allow { Shared.copy(value) } } label: {
                VStack(alignment: .leading, spacing: 2) {
                    title.font(.footnote).foregroundStyle(.secondary)
                    Text(verbatim: secret && (!shown || captured) ? "••••••••••" : value).font(.body.monospaced())
                        .multilineTextAlignment(.leading).privacySensitive(secret)
                }
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
            }
            .buttonStyle(.plain).disabled(!visible).accessibilityHint(Text("Copies the value"))
            if secret, visible, !captured {
                Button { if shown { shown = false } else { allow { shown = true } } } label: {
                    Image(systemName: shown ? "eye.slash" : "eye").foregroundStyle(.secondary).frame(width: 44, height: 44)
                }
                .buttonStyle(.plain).accessibilityLabel(Text(shown ? "Hide" : "Show"))
            }
            if let link {
                Link(destination: link) { Image(systemName: "arrow.up.right").foregroundStyle(.secondary).frame(width: 44, height: 44) }
                    .accessibilityLabel(Text("Open the site"))
            }
        }
    }
}
