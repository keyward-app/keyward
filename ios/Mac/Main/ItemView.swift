import KeywardKit
import SwiftUI

/// The item in its panel: the main card, and every group in place, for there is room.
struct ItemView: View {
    let id: String
    @Environment(AppModel.self) private var model
    @Environment(Desk.self) private var desk
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var editing = false
    @State private var deleting = false
    @State private var confirmed = false
    @State private var asking: (() -> Void)?
    @State private var allSites = false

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
        .page()
        .onAppear { model.noteOpened(id) }
        .bar { if let item { actions(item) } }
        // Alone at the bottom: deleting for good is at the other end of the screen, in a menu.
        .safeAreaInset(edge: .bottom) {
            if let item, item.isTrashed, item.canEdit {
                Button { run { try await $0.restore(id) } } label: { Label("Restore", image: "arrow.uturn.backward").font(.kwBody.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 44) }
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
                Button { desk.mapped = Desk.MapSeed(id: id) } label: { Image("nodes") }.help(Text("Map of relations")).accessibilityLabel(Text("Map of relations"))
                // The form holds every secret of the item, and shows them without asking.
                Button { guarded(item) { model.secret(strict: item.kind == .sshKey) { editing = true } } } label: { Image("pencil") }.accessibilityLabel(Text("Edit"))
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
        return ScrollView {
            VStack(spacing: 16) {
                hero(item)
                HealthRows(item: item)
                if item.hasTOTP, item.totp == nil { Rows { wrongCode(item) } }
                if !names.isEmpty {
                    Rows {
                        ForEach(names, id: \.self) { name in
                            ValueRow(title: Text(fieldTitle(name)), secret: ItemKind.secretFields.contains(name),
                                     visible: name != "password" || item.canViewPassword, strict: name == "privateKey", value: item.value(name) ?? "") { guarded(item, $0) }
                        }
                    }
                }
                if item.kind == .note, let notes = item.notes, !notes.isEmpty {
                    Rows { ValueRow(title: Text("Note"), secret: item.needsReprompt, unseen: true, value: notes) { guarded(item, $0) } }
                }
                if !item.sites.isEmpty {
                    Rows {
                        ForEach(Array(item.sites.prefix(allSites ? .max : Self.maxSites).enumerated()), id: \.offset) { _, site in SiteRow(site: site) }
                        if !allSites, item.sites.count > Self.maxSites { Button("Show all \(item.sites.count)") { allSites = true }.foregroundStyle(Theme.accent) }
                    }
                }
                if item.needsReprompt, !confirmed, !groups.isEmpty {
                    Rows { Button { guarded(item) {} } label: { Label("Show the rest", image: "eye") } }
                } else {
                    ForEach(groups, id: \.self) { group in
                        VStack(alignment: .leading, spacing: 6) {
                            // Files and old passwords open on a screen of their own.
                            if group.isInline { Text(group.title).font(.kwSmall).foregroundStyle(Theme.dim).padding(.horizontal, 16).accessibilityAddTraits(.isHeader) }
                            Rows { if group.isInline { ItemGroupRows(item: item, group: group) { guarded(item, $0) } } else { line(group, item) } }
                        }
                    }
                }
                Text(facts(item)).font(.kwSmall).foregroundStyle(Theme.dim).padding(.horizontal, 16).frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: Panels<EmptyView>.width).padding(.horizontal, 14).padding(.top, 6).padding(.bottom, 20).frame(maxWidth: .infinity)
        }
    }

    private func facts(_ item: Item) -> String {
        [String(spoken: item.kind.word), item.changed.isEmpty ? nil : String(spoken: "Changed") + ": " + item.changed.day].compactMap(\.self).joined(separator: " · ")
    }

    private func line(_ group: ItemGroup, _ item: Item) -> some View {
        NavigationLink { ItemGroupView(item: item, group: group) { guarded(item, $0) } } label: {
            HStack(spacing: 12) {
                Image(decorative: group.icon).foregroundStyle(Theme.dim).frame(width: 22)
                Text(group.title)
                Spacer()
                if group.count(in: item) > 0 { Text(group.count(in: item), format: .number).foregroundStyle(Theme.dim) }
                Image(decorative: "chevron.right").font(.kwSmall).foregroundStyle(Theme.dim)
            }
        }
    }

    /// The main card: what the item is, its code, and what is copied from it most.
    private func hero(_ item: Item) -> some View {
        let user = item.kind == .login && !item.subtitle.isEmpty ? item.subtitle : nil, password = item.canViewPassword && item.kind == .login ? item.value("password") : nil
        return VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 14) {
                    ItemIcon(item: item, size: 52).environment(\.colorScheme, Theme.onMain(scheme))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.owner(item)).font(.kwSecond).foregroundStyle(Theme.mainDim)
                        Text(verbatim: item.name).font(.kwLead.weight(.bold)).foregroundStyle(Theme.mainOn)
                    }
                }
                if let totp = item.totp {
                    CodeLine(totp: totp, onMain: true, locked: item.needsReprompt && !confirmed) { guarded(item, $0) }
                }
            }
            .padding(.horizontal, 4)
            if password != nil || user != nil {
                let buttons = Group {
                    if let password { HeroButton(title: "Password", icon: "doc.on.doc", warm: true) { done in guarded(item) { model.secret { Shared.copy(password); done() } } } }
                    if let totp = item.totp { HeroButton(title: "Code", icon: "clock") { done in guarded(item) { model.secret { Shared.copy(totp.code()); done() } } } }
                    else if let user { HeroButton(title: "Username", icon: "person") { done in Shared.copy(user); done() } }
                }
                // One under another where large text leaves no room beside.
                ViewThatFits(in: .horizontal) { HStack(spacing: 10) { buttons }; VStack(spacing: 10) { buttons } }
            }
        }
        .padding(18).frame(maxWidth: .infinity, alignment: .leading)
        .background { RoundedRectangle(cornerRadius: Theme.hero, style: .continuous).fill(Theme.main).panelShadow() }
    }

    private func wrongCode(_ item: Item) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("One-time code").font(.kwSmall).foregroundStyle(.secondary)
            ErrorLine(text: String(spoken: "This is not a one-time code secret. Compare it with the site, or clear the field."))
            if let stored = item.value("totp") { ValueRow(title: Text("What is stored"), secret: true, value: stored) { guarded(item, $0) } }
        }
    }
}

private extension ItemKind {
    var word: String.LocalizationValue {
        switch self {
        case .login: "Login"
        case .note: "Note"
        case .card: "Card"
        case .identity: "Identity"
        case .sshKey: "SSH key"
        }
    }
}

/// A press anywhere on it copies; the sign of that shows under the pointer.
struct ValueRow: View {
    let title: Text
    var secret = false
    var unseen = false
    var visible = true
    /// Asked about even within the pause.
    var strict = false
    let value: String
    var link: URL?
    let allow: (@escaping () -> Void) -> Void
    @Environment(AppModel.self) private var model
    @State private var shown = false
    @State private var copied = Copied()

    var body: some View {
        HStack(spacing: 4) {
            Button(action: copy) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        (copied.on ? Text("Copied") : title).font(.kwSmall).foregroundStyle(Theme.dim)
                        Group {
                            if covered, !shown { Text(verbatim: "••••••••••") }
                            else if secret { Text(secret: value).accessibilityLabel(Text(verbatim: value)) }
                            else { Text(verbatim: value) }
                        }
                        .font(secret ? .kwMono : .kwBody).multilineTextAlignment(.leading).privacySensitive(secret)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(RowButton()).disabled(!visible).accessibilityHint(Text("Copies the value"))
            if covered, visible {
                Button { if shown { shown = false } else { allowed { shown = true } } } label: { side(shown ? "eye.slash" : "eye") }
                    .buttonStyle(Press()).accessibilityLabel(Text(shown ? "Hide" : "Show"))
            }
            if visible, link == nil {
                Button { copy() } label: { side(copied.on ? "checkmark" : "doc.on.doc") }.buttonStyle(Press()).accessibilityHidden(true)
            }
            if let link { Link(destination: link) { side("arrow.up.right") }.buttonStyle(Press()).accessibilityLabel(Text("Open the site")) }
        }
    }

    /// A note is plain to see until the person asks for every secret to be confirmed.
    private var covered: Bool { secret || unseen && model.coversSecrets }

    private func allowed(_ work: @escaping () -> Void) { allow { if secret || unseen { model.secret(strict: strict, work) } else { work() } } }

    private func copy() { allowed { Shared.copy(value); withAnimation { copied.note() } } }

    private func side(_ icon: String) -> some View { Image(decorative: icon).contentTransition(.symbolEffect(.replace)).foregroundStyle(Theme.dim).frame(width: 32, height: 32).hovers(in: .circle).contentShape(.circle) }
}
