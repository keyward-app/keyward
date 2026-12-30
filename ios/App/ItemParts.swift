import KeywardKit
import SwiftUI

extension AppModel {
    /// Whose the item is.
    func owner(_ item: Item) -> String {
        snapshot?.organizations.first { $0.id == item.organizationID }?.name ?? String(spoken: "Personal")
    }
}

/// A guarded item asks for the master password before `asking` goes on.
private struct AsksPassword: ViewModifier {
    @Binding var asking: (() -> Void)?
    let confirmed: () -> Void
    @Environment(AppModel.self) private var model
    @State private var password = ""

    func body(content: Content) -> some View {
        content.alert("Master password", isPresented: Binding { asking != nil } set: { if !$0 { asking = nil } }) {
            SecureField("Master password", text: $password)
            Button("Continue") {
                let next = asking, typed = password
                password = ""
                Task {
                    do { try await model.vault?.check(password: typed); confirmed(); model.withoutAsking { next?() } } catch { model.problem = describe(error) }
                }
            }
            Button("Cancel", role: .cancel) { password = "" }
        } message: { Text("This item asks for the password again.") }
    }
}

extension View {
    func asksPassword(_ asking: Binding<(() -> Void)?>, confirmed: @escaping () -> Void = {}) -> some View { modifier(AsksPassword(asking: asking, confirmed: confirmed)) }
}

/// What a card names in one line and shows on a screen of its own.
enum ItemGroup: CaseIterable {
    case sites, passkeys, fields, notes, attachments, history

    func count(in item: Item) -> Int {
        switch self {
        case .sites: item.sites.count
        case .passkeys: item.passkeys.count
        case .fields: item.fields.count { $0.kind != .linked }
        case .notes: item.kind != .note && item.notes?.isEmpty == false ? 1 : 0
        case .attachments: item.attachments.count
        case .history: item.canViewPassword ? item.passwordHistory.count : 0
        }
    }

    /// Holds nothing to guard. The rest asks before it opens: the question cannot be shown over the group's own screen.
    var isOpen: Bool { self == .sites }

    /// Shown on the card itself where there is room.
    var isInline: Bool { self != .attachments && self != .history }

    var title: LocalizedStringKey {
        switch self {
        case .sites: "Sites"
        case .passkeys: "Passkeys"
        case .fields: "Fields"
        case .notes: "Notes"
        case .attachments: "Attachments"
        case .history: "Password history"
        }
    }

    var icon: String {
        switch self {
        case .sites: "globe"
        case .passkeys: "person.badge.key"
        case .fields: "list.bullet.rectangle"
        case .notes: "doc.text"
        case .attachments: "paperclip"
        case .history: "clock.arrow.circlepath"
        }
    }
}

struct SiteRow: View {
    let site: SavedSite

    var body: some View { ValueRow(title: Text("Address"), value: site.text, link: link) { $0() } }

    /// Only web addresses open: a stored one must not launch another scheme.
    private var link: URL? {
        guard site.rule != .regularExpression, let url = URL(string: site.text.contains("://") ? site.text : "https://" + site.text),
              ["http", "https"].contains(url.scheme) else { return nil }
        return url
    }
}

/// One group of a card.
struct ItemGroupView: View {
    let item: Item
    let group: ItemGroup
    let allow: (@escaping () -> Void) -> Void

    var body: some View {
        if group == .attachments { AttachmentsScreen(item: item, allow: allow) } else { list }
    }

    private var list: some View {
        Panels {
            ItemGroupRows(item: item, group: group, allow: allow)
        }
        .overlay { if group == .passkeys, item.passkeys.isEmpty { Empty("Nothing here") } }
        .page().barTitle(group.title).navigationBarTitleDisplayMode(.inline)
    }
}

/// What a group holds, but for the files.
struct ItemGroupRows: View {
    let item: Item
    let group: ItemGroup
    let allow: (@escaping () -> Void) -> Void

    var body: some View {
        switch group {
        case .sites: ForEach(Array(item.sites.enumerated()), id: \.offset) { _, site in SiteRow(site: site) }
        case .passkeys:
            ForEach(item.passkeys.sorted { ($0.rpID, $0.credentialID) < ($1.rpID, $1.credentialID) }, id: \.credentialID) { passkey in
                NavigationLink { PasskeyView(item: item, passkey: passkey, allow: allow) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: passkey.rpID)
                        if let user = passkey.userName, !user.isEmpty { Text(verbatim: user).font(.kwSmall).foregroundStyle(.secondary) }
                    }
                }
            }
        case .fields:
            ForEach(Array(item.fields.filter { $0.kind != .linked }.enumerated()), id: \.offset) { _, field in
                ValueRow(title: Text(verbatim: field.name), secret: field.kind == .hidden, value: field.value) { $0() }
            }
        case .notes: ValueRow(title: Text("Note"), unseen: true, value: item.notes ?? "") { $0() }
        case .attachments: EmptyView()
        case .history:
            ForEach(Array(item.passwordHistory.enumerated()), id: \.offset) { _, entry in
                ValueRow(title: Text(verbatim: entry.date.day), secret: true, value: entry.password) { $0() }
            }
        }
    }
}

/// One passkey. Only the names are a person's to change: the rest is what the site knows it by.
struct PasskeyView: View {
    let item: Item
    let passkey: Passkey
    let allow: (@escaping () -> Void) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var user: String
    @State private var name: String
    @State private var busy = false
    @State private var deleting = false

    init(item: Item, passkey: Passkey, allow: @escaping (@escaping () -> Void) -> Void) {
        (self.item, self.passkey, self.allow) = (item, passkey, allow)
        _user = State(initialValue: passkey.userName ?? "")
        _name = State(initialValue: passkey.userDisplayName ?? "")
    }

    private var editable: Bool { item.canEdit && !item.isTrashed }
    private var changed: Bool { user != passkey.userName ?? "" || name != passkey.userDisplayName ?? "" }

    var body: some View {
        Panels(form: true) {
            Section {
                LabeledContent("Site") { Text(verbatim: passkey.rpID).textSelection(.enabled) }
                if let site = passkey.rpName, !site.isEmpty, site != passkey.rpID { LabeledContent("Site name") { Text(verbatim: site) } }
                if let created { LabeledContent("Created") { Text(created, format: .dateTime.year().month().day()) } }
            }
            Section {
                Field(title: "Username", text: $user, boxed: false)
                Field(title: "Display name", text: $name, boxed: false)
            } footer: { Text("Shown when you choose a passkey. The site itself does not see the change.") }
            .disabled(!editable || busy)
            if editable {
                Section { Button("Delete the passkey", role: .destructive) { allow { deleting = true } }.disabled(busy) }
            }
        }
        .page().scrollDismissesKeyboard(.interactively).barTitle(Text(verbatim: passkey.rpID)).navigationBarTitleDisplayMode(.inline)
        .bar {
            if editable {
                ToolbarItem(placement: .confirmationAction) {
                    if busy { ProgressView() } else { Button("Save") { allow(save) }.disabled(!changed) }
                }
            }
        }
        .confirmationDialog("Delete the passkey?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete the passkey", role: .destructive) { run { try await $0.remove(passkey: passkey.credentialID, from: item.id) } }
        } message: { Text("You will not be able to sign in to the site with it. This cannot be undone.") }
    }

    private var created: Date? {
        passkey.creationDate.flatMap(\.date)
    }

    private func save() {
        var edited = passkey
        (edited.userName, edited.userDisplayName) = (user, name)
        run { [edited] in try await $0.save(edited, in: item.id) }
    }

    private func run(_ work: @escaping (Vault) async throws -> Void) {
        busy = true
        Task {
            do { try await model.write(work); dismiss() } catch { model.problem = describe(error) }
            busy = false
        }
    }
}

extension String {
    /// A moment as servers write it.
    var date: Date? { (try? Date(self, strategy: .iso8601)) ?? (try? Date(self, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))) }

    /// The day in the system's format.
    var day: String { date?.formatted(date: .abbreviated, time: .omitted) ?? String(prefix(10)) }
}
