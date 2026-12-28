import KeywardKit
import SwiftUI

struct ItemView: View {
    let id: String
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var editing = false
    @State private var deleting = false
    @State private var confirmed = false
    @State private var asking: (() -> Void)?
    @State private var opened: ItemGroup?

    private static let maxSites = 4

    private var item: Item? { model.snapshot?.items.first { $0.id == id } }

    var body: some View {
        Group {
            if let item { content(item) } else {
                Empty("This item is gone", scene: .nothing).task {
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
        // Alone at the bottom: deleting for good is at the other end of the screen, in a menu.
        .safeAreaInset(edge: .bottom) {
            if let item, item.isTrashed, item.canEdit {
                Button { run { try await $0.restore(id) } } label: { Label("Restore", image: "arrow.uturn.backward").font(.body.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 44) }
                    .glassButton(prominent: true).padding(.horizontal, 16).padding(.bottom, 8)
            }
        }
        .sheet(isPresented: $editing) { if let item { EditorView(draft: ItemDraft(editing: item)) } }
        .asksPassword($asking) { confirmed = true }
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
                if item.canEdit {
                    Menu { Button("Delete forever", image: .trash, role: .destructive) { deleting = true } } label: { Image("ellipsis") }
                        .accessibilityLabel(Text("More"))
                }
            } else if item.canEdit {
                Button { guarded(item) { editing = true } } label: { Image("pencil") }.accessibilityLabel(Text("Edit"))
                Menu {
                    MoveMenu(item: item)
                    Button("Move to trash", image: .trash, role: .destructive) { run { try await $0.trash(id) } }
                } label: { Image("ellipsis") }
                .accessibilityLabel(Text("More"))
            }
        }
    }

    private func content(_ item: Item) -> some View {
        let names = item.kind.fieldNames.filter { $0 != "totp" && item.value($0)?.isEmpty == false }
        let groups = ItemGroup.allCases.filter {
            $0 != .sites && $0.count(in: item) > 0 || ($0 == .attachments && item.canEdit && !item.isTrashed)
        }
        return VStack(spacing: 16) {
            hero(item)
            if item.hasTOTP, item.totp == nil { Card { wrongCode(item) } }
            if !names.isEmpty {
                Card {
                    ForEach(names, id: \.self) { name in
                        ValueRow(title: Text(fieldTitle(name)), secret: ItemKind.secretFields.contains(name),
                                 visible: name != "password" || item.canViewPassword, value: item.value(name) ?? "") { guarded(item, $0) }
                    }
                }
            }
            if item.kind == .note, let notes = item.notes, !notes.isEmpty {
                Card { ValueRow(title: Text("Note"), secret: item.needsReprompt, unseen: true, value: notes) { guarded(item, $0) } }
            }
            if !item.sites.isEmpty {
                Card {
                    ForEach(Array(item.sites.prefix(Self.maxSites).enumerated()), id: \.offset) { _, site in SiteRow(site: site) }
                    if item.sites.count > Self.maxSites { line(.sites, item) }
                }
            }
            if !groups.isEmpty { Card { ForEach(groups, id: \.self) { line($0, item) } } }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.top, 4).padding(.bottom, 16).fitted()
        .navigationDestination(item: $opened) { group in ItemGroupView(item: item, group: group) { guarded(item, $0) } }
    }

    private func line(_ group: ItemGroup, _ item: Item) -> some View {
        Button { if group.isOpen { opened = group } else { guarded(item) { opened = group } } } label: {
            HStack(spacing: 12) {
                Image(decorative: group.icon).foregroundStyle(.secondary).frame(width: 26)
                Text(group.title)
                Spacer()
                if group != .notes, group.count(in: item) > 0 { Text(group.count(in: item), format: .number).foregroundStyle(.secondary) }
                Image(decorative: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            }
            .frame(minHeight: 32).contentShape(.rect)
        }
        .buttonStyle(Press()).foregroundStyle(.primary)
    }

    /// The main card: what the item is, its code, and what is copied from it most.
    private func hero(_ item: Item) -> some View {
        let user = item.kind == .login && !item.subtitle.isEmpty ? item.subtitle : nil, password = item.canViewPassword && item.kind == .login ? item.value("password") : nil
        return VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 14) {
                    ItemIcon(item: item, size: 52).environment(\.colorScheme, Theme.onMain(scheme))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(owner(item)).font(.subheadline).foregroundStyle(Theme.mainDim)
                        Text(verbatim: item.name).font(.title2.weight(.bold)).foregroundStyle(Theme.mainOn)
                    }
                }
                if let totp = item.totp {
                    if item.needsReprompt, !confirmed {
                        Button { guarded(item) {} } label: { Text(verbatim: "••• •••").font(.kwHeroCode).foregroundStyle(Theme.mainOn).frame(minHeight: 44).contentShape(.rect) }
                            .buttonStyle(Press()).accessibilityLabel(Text("One-time code")).accessibilityHint(Text("Show"))
                    } else { CodeLine(totp: totp, onMain: true) }
                }
            }
            .padding(.horizontal, 4)
            if password != nil || user != nil {
                let buttons = Group {
                    if let password { HeroButton(title: "Password", icon: "doc.on.doc", warm: true) { done in guarded(item) { Shared.copy(password); done() } } }
                    if let totp = item.totp { HeroButton(title: "Code", icon: "clock") { done in guarded(item) { Shared.copy(totp.code()); done() } } }
                    else if let user { HeroButton(title: "Username", icon: "person") { done in Shared.copy(user); done() } }
                }
                // One under another where large text leaves no room beside.
                ViewThatFits(in: .horizontal) { HStack(spacing: 10) { buttons }; VStack(spacing: 10) { buttons } }
            }
        }
        .padding(18).frame(maxWidth: .infinity, alignment: .leading)
        .background { RoundedRectangle(cornerRadius: Theme.hero).fill(Theme.main).panelShadow() }
    }

    private func wrongCode(_ item: Item) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("One-time code").font(.footnote).foregroundStyle(.secondary)
            ErrorLine(text: String(spoken: "This is not a one-time code secret. Compare it with the site, or clear the field."))
            if let stored = item.value("totp") { ValueRow(title: Text("What is stored"), secret: true, value: stored) { guarded(item, $0) } }
        }
    }

    private func owner(_ item: Item) -> String {
        model.snapshot?.organizations.first { $0.id == item.organizationID }?.name ?? String(spoken: "Personal")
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
                    do { try await model.vault?.check(password: typed); confirmed(); next?() } catch { model.problem = describe(error) }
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

private struct SiteRow: View {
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
private struct ItemGroupView: View {
    let item: Item
    let group: ItemGroup
    let allow: (@escaping () -> Void) -> Void

    var body: some View {
        if group == .attachments { AttachmentsScreen(item: item, allow: allow) } else { list }
    }

    private var list: some View {
        Panels {
            switch group {
            case .sites: ForEach(Array(item.sites.enumerated()), id: \.offset) { _, site in SiteRow(site: site) }
            case .passkeys:
                ForEach(item.passkeys.sorted { ($0.rpID, $0.credentialID) < ($1.rpID, $1.credentialID) }, id: \.credentialID) { passkey in
                    NavigationLink { PasskeyView(item: item, passkey: passkey, allow: allow) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: passkey.rpID)
                            if let user = passkey.userName, !user.isEmpty { Text(verbatim: user).font(.footnote).foregroundStyle(.secondary) }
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
        .overlay { if group == .passkeys, item.passkeys.isEmpty { Empty("Nothing here") } }
        .page().navigationTitle(group.title).navigationBarTitleDisplayMode(.inline)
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
        .page().scrollDismissesKeyboard(.interactively).navigationTitle(Text(verbatim: passkey.rpID)).navigationBarTitleDisplayMode(.inline)
        .toolbar {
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

struct ValueRow: View {
    let title: Text
    var secret = false
    /// Shown at once, yet kept out of screenshots.
    var unseen = false
    var visible = true
    let value: String
    var link: URL?
    let allow: (@escaping () -> Void) -> Void
    @State private var shown = false
    @State private var copied = Copied()
    @Environment(\.isSceneCaptured) private var captured

    var body: some View {
        HStack(spacing: 0) {
            Button { allow { Shared.copy(value); copied.note() } } label: {
                VStack(alignment: .leading, spacing: 2) {
                    (copied.on ? Text("Copied") : title).font(.footnote).foregroundStyle(.secondary)
                    Group {
                        if secret, !shown || captured { Text(verbatim: "••••••••••") }
                        else if secret { Unseen { Text(secret: value) }.accessibilityElement().accessibilityLabel(Text(verbatim: value)) }
                        else if unseen { Unseen(value).accessibilityElement().accessibilityLabel(Text(verbatim: value)) }
                        else { Text(verbatim: value) }
                    }
                    .font(secret ? .body.monospaced() : .body).multilineTextAlignment(.leading).privacySensitive(secret)
                }
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
            }
            .buttonStyle(.plain).disabled(!visible).accessibilityHint(Text("Copies the value"))
            if secret, visible, !captured {
                Button { if shown { shown = false } else { allow { shown = true } } } label: {
                    Image(decorative: shown ? "eye.slash" : "eye").foregroundStyle(.secondary).frame(width: 44, height: 44)
                }
                .buttonStyle(.plain).accessibilityLabel(Text(shown ? "Hide" : "Show"))
            }
            if let link {
                Link(destination: link) { Image(decorative: "arrow.up.right").foregroundStyle(.secondary).frame(width: 44, height: 44) }
                    .accessibilityLabel(Text("Open the site"))
            } else if visible {
                Button { allow { Shared.copy(value); copied.note() } } label: {
                    Image(decorative: copied.on ? "checkmark" : "doc.on.doc").font(.subheadline).foregroundStyle(.secondary).frame(width: 36, height: 44).contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityHidden(true)
            }
        }
    }
}

private extension String {
    /// A moment as servers write it.
    var date: Date? { (try? Date(self, strategy: .iso8601)) ?? (try? Date(self, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))) }

    /// The day in the system's format.
    var day: String { date?.formatted(date: .abbreviated, time: .omitted) ?? String(prefix(10)) }
}
