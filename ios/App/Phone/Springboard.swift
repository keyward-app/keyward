import KeywardKit
import SwiftUI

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
    @State private var scanning = false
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
                Button { Task { await model.lockByHand() } } label: { Image("lock") }.accessibilityLabel(Text("Lock"))
            }
            if !arranging {
                ToolbarItem(placement: .topBarLeading) {
                    Button { scanning = true } label: { Image("qrcode.viewfinder") }.accessibilityLabel(Text("Scan a QR code"))
                }
            }
            if !organizations.isEmpty {
                ToolbarTitleMenu {
                    Picker("Vault", selection: $model.space) {
                        Label(title(.personal), image: "person").tag(Space.personal)
                        ForEach(organizations) { Label(title(.organization($0)), image: "building.2").tag(Space.organization($0)) }
                        Label(title(.all), image: "square.stack").tag(Space.all)
                    }
                    Button("Organizations", image: .gearshape) { listing = true }
                }
            }
            if !arranging {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink { SettingsView() } label: { Image("gearshape") }.accessibilityLabel(Text("Settings"))
                }
            }
            ToolbarItem(placement: .primaryAction) {
                if arranging { Button { grow(nil); arranging = false } label: { Image("checkmark") }.accessibilityLabel(Text("Done")) }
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
        .scansCodes(isPresented: $scanning)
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
                            Empty("The vault is empty", scene: .locked, detail: Text("Add the first item with the plus button."))
                        } else { Empty("Nothing here") }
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

private extension TileCell {
    /// The icon and both lines, with nothing to spare.
    static var least: CGFloat {
        IconShape.size + 5 + UIFont.preferredFont(forTextStyle: .caption1).lineHeight + UIFont.preferredFont(forTextStyle: .caption2).lineHeight
    }
}
