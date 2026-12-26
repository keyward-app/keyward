import KeywardKit
import SwiftUI

extension ItemKind {
    var icon: String {
        switch self {
        case .login: "globe"
        case .note: "doc.text"
        case .card: "creditcard"
        case .identity: "person.text.rectangle"
        case .sshKey: "key.horizontal"
        }
    }

    var single: LocalizedStringKey {
        switch self {
        case .login: "Login"
        case .note: "Note"
        case .card: "Card"
        case .identity: "Identity"
        case .sshKey: "SSH key"
        }
    }
}

struct NewItemMenu: View {
    let place: Place
    @Binding var new: EditorSeed?
    var generate: (() -> Void)?
    var folders: (() -> Void)?
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu {
            ForEach(ItemKind.allCases, id: \.self) { kind in
                Button { new = place.draft(kind, model).map { EditorSeed(draft: $0) } } label: { Label(kind.single, systemImage: kind.icon) }
                    .disabled(place.draft(kind, model) == nil)
            }
            if generate != nil || folders != nil { Divider() }
            if let folders { Button("Folders", systemImage: "folder", action: folders) }
            if let generate { Button("Generate a password", systemImage: "wand.and.stars", action: generate) }
        } label: { Image(systemName: "plus") }
        .accessibilityLabel(Text("New item"))
    }
}

extension ItemKind {
    var color: Color {
        switch self {
        case .login: .blue
        case .note: .orange
        case .card: .green
        case .identity: .purple
        case .sshKey: .gray
        }
    }
}

/// Whose items: the title. Folders first, then the items outside them, on pages like the phone's own home screen.
struct HomeView: View {
    private enum Cell: Identifiable {
        case folder(FolderTile), item(Item)

        var id: String {
            switch self {
            case .folder(let tile): "folder " + (tile.place.folderID ?? "")
            case .item(let item): item.id
            }
        }
    }

    private struct Opened: Equatable {
        /// Not the place itself: that one changes with the folder's name.
        let id: String?
        let from: UnitPoint
    }

    @Environment(AppModel.self) private var model
    @AppStorage("language", store: Shared.defaults) private var language = Language.system
    @State private var new: EditorSeed?
    @State private var page = 0
    @State private var generating = false
    @State private var filter: ItemKind?
    @State private var opened: Opened?
    /// The item grown to be renamed.
    @State private var grown: String?
    @State private var managing = false
    @State private var listing = false
    @State private var target: Place?
    @State private var overHome = false
    /// An item is being dragged: the trash is up from below, and gone with the release.
    @State private var dragging = false
    @State private var arranging = false
    @State private var shown: String?
    @Environment(\.accessibilityReduceMotion) private var still

    private static let maxPages = 3

    private var organizations: [Snapshot.Named] { model.snapshot?.organizations ?? [] }

    private func title(_ space: Space) -> String {
        func spoken(_ key: String.LocalizationValue) -> String { String(localized: key, bundle: language.bundle, locale: language.locale) }
        return switch space {
        case .all: organizations.isEmpty ? spoken("Vault") : spoken("All vaults")
        case .personal: spoken("Personal")
        case .organization(let organization): organization.name
        }
    }

    var body: some View {
        @Bindable var model = model
        // An empty folder stays in the list of folders. One that is open stays open while its last item leaves.
        let tiles = model.folderTiles.filter { !$0.items.isEmpty || $0.place.folderID == opened?.id }, open = opened.flatMap { opened in tiles.first { $0.place.folderID == opened.id } }
        let item = grown.flatMap { id in model.items.first { $0.id == id && !$0.isTrashed } }, covered = open != nil || item != nil
        ZStack {
            springboard(tiles)
                .blur(radius: covered ? 18 : 0).opacity(covered ? 0.8 : 1)
                .allowsHitTesting(!covered).accessibilityHidden(covered)
            if let open, let opened {
                FolderPanel(tile: open, arranging: $arranging, choose: choose) { show(nil) }
                    .blur(radius: item == nil ? 0 : 14).opacity(item == nil ? 1 : 0.4).allowsHitTesting(item == nil).accessibilityHidden(item != nil)
                    .transition(still ? .opacity : .scale(scale: 0.15, anchor: opened.from).combined(with: .opacity))
            }
            if let item { ItemPanel(item: item) { grow(nil) }.transition(still ? .opacity : .scale(scale: 0.4).combined(with: .opacity)) }
        }
        .page().navigationTitle(Text(verbatim: title(model.space))).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { Task { await model.lockByHand() } } label: { Image(systemName: "lock") }.accessibilityLabel(Text("Lock"))
            }
            if !organizations.isEmpty {
                ToolbarTitleMenu {
                    Picker("Vault", selection: $model.space) {
                        Label(title(.personal), systemImage: "person").tag(Space.personal)
                        ForEach(organizations) { Label(title(.organization($0)), systemImage: "building.2").tag(Space.organization($0)) }
                        Label(title(.all), systemImage: "square.stack").tag(Space.all)
                    }
                    Button("Organizations", systemImage: "gearshape") { listing = true }
                }
            }
            if !arranging {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink { SettingsView() } label: { Image(systemName: "gearshape") }.accessibilityLabel(Text("Settings"))
                }
            }
            ToolbarItem(placement: .primaryAction) {
                if arranging { Button { grow(nil); arranging = false } label: { Image(systemName: "checkmark") }.accessibilityLabel(Text("Done")) }
                else if let open { if open.place.draft(.login, model) != nil { NewItemMenu(place: open.place, new: $new) } }
                else { NewItemMenu(place: .all, new: $new, generate: { generating = true }) { managing = true } }
            }
        }
        .onChange(of: model.space) { (page, opened, grown, arranging, filter) = (0, nil, nil, false, nil) }
        .onChange(of: filter) { page = 0 }
        .onChange(of: dragging) { if dragging { arranging = true } }
        .onDisappear { arranging = false }
        .sensoryFeedback(trigger: arranging) { _, now in now ? .impact : nil }
        .navigationDestination(item: $shown) { ItemView(id: $0) }
        .navigationDestination(isPresented: $managing) { FoldersView() }
        .navigationDestination(isPresented: $listing) { OrganizationsView() }
        .sheet(item: $new) { EditorView(draft: $0.draft) }
        .sheet(isPresented: $generating) {
            NavigationStack {
                GeneratorView().navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { generating = false } } }
            }
        }
    }

    private func show(_ next: Opened?) {
        withAnimation(still ? .easeOut(duration: 0.16) : .spring(duration: 0.32, bounce: 0.12)) { opened = next }
    }

    private func grow(_ id: String?) {
        withAnimation(still ? .easeOut(duration: 0.16) : .spring(duration: 0.32, bounce: 0.12)) { grown = id }
    }

    /// A touched item opens; while icons are arranged, it grows to be renamed.
    private func choose(_ item: Item) {
        if !arranging { shown = item.id } else if item.canEdit { grow(item.id) }
    }

    /// Fills the space it has; the scroll view is there for pull to sync.
    private func springboard(_ tiles: [FolderTile]) -> some View {
        let present = Set(model.shown.map(\.kind)), kinds = [ItemKind.login, .card, .note, .identity, .sshKey].filter(present.contains)
        let kind = filter.flatMap { present.contains($0) ? $0 : nil }
        // One kind is taken out of the folders too, and goes on for as many pages as it needs.
        let cells = kind.map { kind in model.byUse(model.shown.filter { $0.kind == kind }).map(Cell.item) } ?? tiles.map(Cell.folder) + model.byUse(model.loose).map(Cell.item)
        // Without the slider nothing else leads to the items past the last page.
        let folders = kind == nil && kinds.count > 1 ? tiles.count : cells.count
        return GeometryReader { space in
            ScrollView {
                VStack(spacing: 0) {
                    Group {
                        if !cells.isEmpty { GeometryReader { pages(cells, folders, $0.size.height) } }
                        else if model.items.isEmpty {
                            ContentUnavailableView("The vault is empty", systemImage: "lock.square", description: Text("Add the first item with the plus button."))
                        } else { ContentUnavailableView("Nothing here", systemImage: "tray") }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    // As tall as the trash that comes up here.
                    Group { if kinds.count > 1 { KindSlider(kinds: kinds, chosen: Binding { kind } set: { filter = $0 }) } else { Color.clear } }
                    .frame(maxWidth: .infinity).frame(height: 84).contentShape(.rect).onTapGesture { arranging = false }
                    .opacity(dragging ? 0 : 1)
                    .overlay { if dragging { TrashZone(items: model.trash, targeted: target == .trash).transition(still ? .opacity : .move(edge: .bottom).combined(with: .opacity)) } }
                    .padding(.horizontal, 16).padding(.bottom, 12).contentShape(.rect)
                    .takesItems(on: .trash) { over in
                        if over { target = .trash } else if target == .trash { target = nil }
                    }
                    .task(id: overHome || target != nil) {
                        let over = overHome || target != nil
                        // Between two targets there is a moment over neither.
                        if !over, (try? await Task.sleep(for: .milliseconds(200))) == nil { return }
                        withAnimation(still ? .easeOut(duration: 0.16) : .spring(duration: 0.36, bounce: 0.2)) { dragging = over }
                    }
                }
                .frame(width: space.size.width, height: space.size.height)
            }
            .scrollBounceBehavior(.always).scrollIndicators(.hidden).refreshable { await model.sync() }
        }
    }

    /// Items stop at a few pages, folders never do: there is no other way to them.
    private func pages(_ cells: [Cell], _ folders: Int, _ height: CGFloat) -> some View {
        // As many rows as fit with air between them, drawn out to the slider below.
        let top: CGFloat = 10, dots: CGFloat = 18, space = height - top - dots
        let rows = max(1, Int(space / (TileCell<EmptyView>.least + 3))), row = space / CGFloat(rows), perPage = rows * 4
        func filled(_ count: Int) -> Int { (count + perPage - 1) / perPage }
        let pages = min(max(Self.maxPages, filled(folders)), filled(cells.count))
        return VStack(spacing: 0) {
            TabView(selection: $page) {
                ForEach(0..<pages, id: \.self) { index in
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 0) {
                        ForEach(Array(cells.dropFirst(index * perPage).prefix(perPage).enumerated()), id: \.element.id) { at, cell in
                            switch cell {
                            case .item(let item): ItemTile(item: item, arranging: $arranging, open: choose)
                            case .folder(let tile):
                                HoldButton(arranging: $arranging) { show(Opened(id: tile.place.folderID, from: UnitPoint(x: (CGFloat(at % 4) + 0.5) / 4, y: (CGFloat(at / 4) + 0.4) * row / height))) } label: { FolderCell(tile: tile, targeted: target == tile.place, swaying: arranging) }
                                    .takesItems(on: tile.place) { over in
                                        if over { target = tile.place } else if target == tile.place { target = nil }
                                    }
                            }
                        }
                    }
                    .environment(\.tileHeight, row)
                    .padding(.horizontal, 16).padding(.top, top).frame(maxHeight: .infinity, alignment: .top).contentShape(.rect)
                    .onTapGesture { arranging = false }
                    // Each page is a hosting view of its own: a drag over it never reaches a target outside the pages.
                    .takesItems(on: nil) { overHome = $0 }
                    .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            HStack(spacing: 8) {
                if pages > 8 { Text(verbatim: "\(page + 1) / \(pages)").font(.caption2).monospacedDigit().foregroundStyle(.secondary) }
                else if pages > 1 {
                    ForEach(0..<pages, id: \.self) { Circle().fill(Color.primary.opacity($0 == page ? 0.8 : 0.2)).frame(width: 7, height: 7) }
                }
            }
            .frame(height: dots).accessibilityHidden(true)
        }
    }
}

/// The icon alone out of the whole tile: what rises under a held finger, as on the phone's own home screen.
struct IconShape: Shape {
    static let size: CGFloat = 60, corner = size * 0.24

    func path(in rect: CGRect) -> Path {
        Path(roundedRect: CGRect(x: rect.midX - Self.size / 2, y: rect.minY, width: Self.size, height: Self.size), cornerRadius: Self.corner, style: .continuous)
    }
}

extension EnvironmentValues { @Entry var tileHeight: CGFloat = 100 }

/// An icon with its name under it, and a smaller line that tells namesakes apart.
struct TileCell<Icon: View>: View {
    let title: String
    let tag: String?
    @ViewBuilder let icon: Icon
    @Environment(\.tileHeight) private var height

    /// The icon and both lines, with nothing to spare.
    static var least: CGFloat {
        IconShape.size + 5 + UIFont.preferredFont(forTextStyle: .caption1).lineHeight + UIFont.preferredFont(forTextStyle: .caption2).lineHeight
    }

    var body: some View {
        VStack(spacing: 6) {
            icon
            VStack(spacing: -1) {
                Text(verbatim: title).font(.caption).lineLimit(1)
                if let tag { Text(verbatim: tag).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
            }
            .padding(.horizontal, 2)
        }
        .foregroundStyle(.primary).frame(maxWidth: .infinity).frame(height: height, alignment: .top).contentShape(.rect)
            .contentShape([.dragPreview, .contextMenuPreview], IconShape())
    }
}

struct ItemCell: View {
    let item: Item

    var body: some View {
        TileCell(title: item.label.title, tag: item.label.tag) { ItemIcon(item: item, size: IconShape.size) }
            .accessibilityElement(children: .ignore).accessibilityLabel(Text(verbatim: item.name))
    }
}

/// An item on the home screen or in an open folder: a touch opens it, a held one is dragged.
struct ItemTile: View {
    let item: Item
    @Binding var arranging: Bool
    let open: (Item) -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        // No context menu here: it opens under the finger, and a drag downwards turns into a choice in it, "Move to trash" too.
        Button { open(item) } label: { ItemCell(item: item) }
            .buttonStyle(Press())
            // Inside what is dragged: outside it, the minus stays under the risen icon.
            .overlay(alignment: .top) {
                if arranging, item.canEdit {
                    Color.clear.frame(width: IconShape.size, height: IconShape.size).allowsHitTesting(false)
                        .overlay(alignment: .topLeading) { RemoveBadge(item: item).offset(x: -15, y: -15) }
                }
            }
            .sways(arranging, seed: item.id.hashValue & 0xff)
            // Asked for when the icon rises, before the finger has moved. The preview is built outside this view's environment.
            .onDrag {
                arranging = true
                let provider = NSItemProvider()
                provider.register(ItemDrag(id: item.id))
                return provider
            } preview: { ItemIcon(item: item, size: IconShape.size, flat: true).contentShape(.dragPreview, IconShape()).environment(model) }
    }
}

struct ItemMenu: View {
    let item: Item
    @Environment(AppModel.self) private var model

    var body: some View {
        if item.kind == .login, !item.needsReprompt {
            if !item.subtitle.isEmpty { Button("Copy username", systemImage: "person") { Shared.copy(item.subtitle) } }
            if item.canViewPassword, let password = item.value("password") {
                Button("Copy password", systemImage: "key") { Shared.copy(password) }
            }
            if let totp = item.totp { Button("Copy code", systemImage: "clock") { Shared.copy(totp.code()) } }
        }
        if !item.isTrashed {
            MoveMenu(item: item)
            if item.canEdit { Button("Move to trash", systemImage: "trash", role: .destructive) { model.move(item, .trash) } }
        }
    }
}

/// A plain item row for Sections; the List draws the chevron and separators.
struct ItemRowLink: View {
    let item: Item
    var body: some View {
        // Not by value: from a screen that was itself opened by a plain link such a link does nothing.
        NavigationLink { ItemView(id: item.id) } label: { ItemRow(item: item) }.contextMenu { ItemMenu(item: item) }
    }
}

struct ItemRows: View {
    let items: [Item]

    var body: some View {
        if items.isEmpty {
            ContentUnavailableView("Nothing here", systemImage: "tray").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List { ForEach(items) { ItemRowLink(item: $0) } }
                .listStyle(.insetGrouped)
        }
    }
}

struct ItemRow: View {
    let item: Item
    var body: some View {
        HStack(spacing: 12) {
            ItemIcon(item: item)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: item.name).lineLimit(1)
                if !item.subtitle.isEmpty { Text(verbatim: item.subtitle).font(.footnote).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 8)
            if item.hasPasskey { Image(systemName: "person.badge.key").foregroundStyle(.secondary).accessibilityLabel(Text("Has a passkey")) }
        }
    }
}

struct PlaceView: View {
    let place: Place
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var new: EditorSeed?

    private var items: [Item] {
        let list = place.items(model)
        return query.isEmpty ? list : list.filter { $0.matches(query) }
    }

    var body: some View {
        ItemRows(items: items)
            .page().navigationTitle(place.title).navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "Name, login or site")
            .refreshable { await model.sync() }
            .toolbar {
                if place.draft(.login, model) != nil { NewItemMenu(place: place, new: $new) }
            }
            .sheet(item: $new) { EditorView(draft: $0.draft) }
    }
}

struct CodesView: View {
    @Environment(AppModel.self) private var model
    @State private var scanning = false
    @State private var draft: EditorSeed?
    @State private var codes: CodeImport?
    @State private var scannedDraft: EditorSeed?
    @State private var scannedCodes: CodeImport?

    var body: some View {
        let items = model.items.filter(\.hasTOTP)
        Group {
            if items.isEmpty {
                ContentUnavailableView("No one-time codes", systemImage: "clock", description: Text("Scan a site's QR code, or the export from Google Authenticator."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(items) { item in
                            HStack(spacing: 14) {
                                ItemIcon(item: item, size: 48)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(verbatim: item.name).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                    if item.needsReprompt { NavigationLink("Open the item to see the code", value: item.id).frame(minHeight: 44) }
                                    else if let totp = item.totp { CodeLine(totp: totp) }
                                    else { NavigationLink("The secret cannot be read. Open the item", value: item.id).frame(minHeight: 44) }
                                }
                            }
                            .padding(.horizontal, 16).padding(.vertical, 10).card()
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 8)
                }
            }
        }
        .page().spokenTitle("Codes").refreshable { await model.sync() }
        .navigationDestination(for: String.self) { ItemView(id: $0) }
        .toolbar { Button { scanning = true } label: { Image(systemName: "qrcode.viewfinder") }.accessibilityLabel(Text("Scan a QR code")) }
        .sheet(isPresented: $scanning, onDismiss: {
            (draft, codes) = (scannedDraft, scannedCodes)
            (scannedDraft, scannedCodes) = (nil, nil)
        }) {
            ScannerView(imported: { scannedCodes = CodeImport(entries: $0) }) { text in
                guard let totp = TOTP(text) else { return }
                var new = ItemDraft(new: .login)
                new.name = totp.issuer ?? totp.account ?? ""
                new.values = ["username": totp.account ?? "", "totp": text]
                scannedDraft = EditorSeed(draft: new)
            }
        }
        .sheet(item: $draft) { EditorView(draft: $0.draft) }
        .sheet(item: $codes) { ImportView(entries: $0.entries) }
    }
}

extension Item {
    /// `[Work] GitLab` reads as GitLab with a small "Work" under it.
    var label: (title: String, tag: String?) {
        guard name.hasPrefix("["), let end = name.firstIndex(of: "]") else { return (name, nil) }
        let tag = name[name.index(after: name.startIndex)..<end].trimmingCharacters(in: .whitespaces)
        let title = name[name.index(after: end)...].trimmingCharacters(in: .whitespaces)
        return tag.isEmpty || title.isEmpty ? (name, nil) : (title, tag)
    }
}

struct EditorSeed: Identifiable { let id = UUID(); let draft: ItemDraft }

struct CodeLine: View {
    let totp: TOTP
    @Environment(\.isSceneCaptured) private var captured

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let code = totp.code(at: context.date), left = totp.remaining(at: context.date)
            Button { Shared.copy(code) } label: {
                HStack {
                    Unseen(captured ? "••• •••" : totp.steam ? code : code.prefix(code.count / 2) + " " + code.suffix(code.count - code.count / 2))
                        .font(.kwCode).lineLimit(1).minimumScaleFactor(0.6)
                    Spacer()
                    Text(verbatim: "\(Int(left.rounded(.up)))").font(.footnote.weight(.semibold)).monospacedDigit()
                        .frame(width: 34, height: 34)
                        .background {
                            Circle().stroke(Color(.tertiarySystemFill), lineWidth: 3)
                            Circle().trim(from: 0, to: left / Double(totp.period)).stroke(left <= 5 ? .red : Theme.accent, style: .init(lineWidth: 3, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                        }
                }
                .frame(minHeight: 44).contentShape(.rect)
            }
            .buttonStyle(Press()).accessibilityLabel(Text("Copy code")).accessibilityValue(Text(verbatim: code))
        }
    }
}
