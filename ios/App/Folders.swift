import KeywardKit
import SwiftUI

enum Space: Hashable {
    case all, personal, organization(Snapshot.Named)

    static let allID = "all"

    /// What the choice is kept as; personal is what is shown until one is made.
    var id: String? {
        switch self {
        case .all: Self.allID
        case .personal: nil
        case .organization(let organization): organization.id
        }
    }
}

enum Place: Hashable {
    case all, loose, folder(Snapshot.Named), collection(Snapshot.Named), trash

    var title: Text {
        switch self {
        case .all: Text("All items")
        case .loose: Text("No folder")
        case .folder(let v), .collection(let v): Text(verbatim: v.name)
        case .trash: Text("Trash")
        }
    }

    var folderID: String? {
        switch self {
        case .folder(let named), .collection(let named): named.id
        case .all, .loose, .trash: nil
        }
    }

    @MainActor func items(_ model: AppModel) -> [Item] {
        switch self {
        case .all: model.shown
        case .loose: model.loose
        case .folder(let folder): model.shown.filter { $0.folderID == folder.id }
        case .collection(let collection): model.shown.filter { $0.collectionIDs.contains(collection.id) }
        case .trash: model.trash
        }
    }

    /// A new item that lands in this place; nil where nothing can be added.
    @MainActor func draft(_ kind: ItemKind, _ model: AppModel) -> ItemDraft? {
        switch self {
        case .collection(let c): return c.readOnly ? nil : ItemDraft(new: kind, organizationID: c.organizationID, collectionIDs: [c.id])
        case .folder(let f):
            guard !f.readOnly else { return nil }
            var draft = ItemDraft(new: kind, organizationID: f.organizationID, collectionIDs: f.collectionID.map { [$0] } ?? [])
            draft.folderID = f.id
            return draft
        case .all:
            guard case .organization(let organization) = model.space else { return ItemDraft(new: kind) }
            return model.snapshot?.writableCollections(of: organization.id).first.map {
                ItemDraft(new: kind, organizationID: organization.id, collectionIDs: [$0.id])
            }
        case .loose: return ItemDraft(new: kind)
        case .trash: return nil
        }
    }
}

extension Snapshot {
    func writableCollections(of organization: String) -> [Named] {
        collections.filter { $0.organizationID == organization && !$0.readOnly }
    }
}

enum FolderEdit {
    case create, rename(Snapshot.Named), delete(Snapshot.Named)
}

struct FolderMenu: View {
    let folder: Snapshot.Named
    @Binding var edit: FolderEdit?

    var body: some View {
        if !folder.readOnly {
            Button("Rename", systemImage: "pencil") { edit = .rename(folder) }
            Button("Delete folder", systemImage: "trash", role: .destructive) { edit = .delete(folder) }
        }
    }
}

private struct FolderEditing: ViewModifier {
    @Binding var edit: FolderEdit?
    @Environment(AppModel.self) private var model
    @State private var name = ""

    private var naming: Bool {
        switch edit {
        case .create, .rename: true
        case .delete, nil: false
        }
    }

    private var folder: Snapshot.Named? {
        switch edit {
        case .rename(let folder), .delete(let folder): folder
        case .create, nil: nil
        }
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: naming) { _, now in if now { name = folder?.name ?? "" } }
            .alert(folder == nil ? "New folder" : "Rename folder", isPresented: Binding { naming } set: { if !$0 { edit = nil } }) {
                TextField("Name", text: $name)
                Button("Save") { [folder] in
                    let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !typed.isEmpty else { return }
                    write { if let folder { try await $0.renameFolder(folder.id, to: typed) } else { try await $0.createFolder(typed) } }
                }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Delete this folder?", isPresented: Binding { folder != nil && !naming } set: { if !$0 { edit = nil } }) {
                Button("Delete", role: .destructive) { [folder] in
                    if let folder { write { try await $0.deleteFolder(folder.id) } }
                }
                Button("Cancel", role: .cancel) {}
            } message: { Text("The items in it stay in the vault.") }
    }

    private func write(_ work: @escaping (Vault) async throws -> Void) {
        Task { do { try await model.write(work) } catch { model.problem = describe(error) } }
    }
}

extension View {
    func folderEditing(_ edit: Binding<FolderEdit?>) -> some View { modifier(FolderEditing(edit: edit)) }
}

/// Every folder of the chosen space, the empty ones too: here they are made, renamed and deleted.
struct FoldersView: View {
    @Environment(AppModel.self) private var model
    @State private var edit: FolderEdit?

    var body: some View {
        let space = model.space, snapshot = model.snapshot, tiles = model.folderTiles, loose = model.loose.count
        List {
            if space.ownsFolders {
                Section {
                    ForEach(tiles.filter { $0.folder?.organizationID == nil && $0.folder != nil }) { row($0) }
                    if loose > 0 { PlaceRow(place: .loose, count: loose, chevron: false) }
                    Button { edit = .create } label: { Label("New folder", systemImage: "folder.badge.plus") }
                } header: { if space == .all, snapshot?.organizations.isEmpty == false { Text("Personal") } }
            }
            ForEach(snapshot?.organizations ?? []) { organization in
                let shared = tiles.filter { $0.organizationID == organization.id }
                if !shared.isEmpty {
                    Section { ForEach(shared) { row($0) } } header: { if space == .all { Text(verbatim: organization.name) } }
                }
            }
        }
        .page().navigationTitle("Folders").navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.sync() }
        .toolbar {
            if space.ownsFolders {
                Button { edit = .create } label: { Image(systemName: "folder.badge.plus") }.accessibilityLabel(Text("New folder"))
            }
        }
        .folderEditing($edit)
    }

    private func row(_ tile: FolderTile) -> some View {
        PlaceRow(place: tile.place, count: tile.items.count, chevron: false)
            .padding(.leading, tile.folder?.collectionID == nil || tile.organizationID == nil ? 0 : 24)
            .contextMenu { if let folder = tile.folder { FolderMenu(folder: folder, edit: $edit) } }
            .swipeActions { if let folder = tile.folder { FolderMenu(folder: folder, edit: $edit) } }
    }
}

/// What a dragged item carries: its id, and only inside the app.
struct ItemDrag: Codable, Transferable {
    let id: String

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .json).visibility(.ownProcess)
    }
}

/// `dropDestination` can only offer a copy, with a green plus by the finger; an item is moved.
private struct ItemDrop: DropDelegate {
    let model: AppModel
    let place: Place?
    let targeted: (Bool) -> Void

    func dropEntered(info: DropInfo) { targeted(true) }
    func dropExited(info: DropInfo) { targeted(false) }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        targeted(false)
        guard let provider = info.itemProviders(for: [.json]).first else { return false }
        _ = provider.loadTransferable(type: ItemDrag.self) { [model, place] loaded in
            guard let dragged = try? loaded.get() else { return }
            Task { @MainActor in model.drop(dragged, on: place) }
        }
        return true
    }
}

private struct TakesItems: ViewModifier {
    let place: Place?
    let targeted: (Bool) -> Void
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.onDrop(of: [.json], delegate: ItemDrop(model: model, place: place, targeted: targeted))
    }
}

extension View {
    /// Items can be dropped here; `place` nil is the home screen itself.
    func takesItems(on place: Place?, targeted: @escaping (Bool) -> Void = { _ in }) -> some View { modifier(TakesItems(place: place, targeted: targeted)) }
}

extension AppModel {
    /// Folders the item can go to: on some servers only those of its own vault.
    func folders(for item: Item) -> [Snapshot.Named] {
        item.canEdit ? snapshot?.folders(for: ItemDraft(editing: item)).filter { !$0.readOnly } ?? [] : []
    }

    /// `place` is what the item was dropped on; nil is the home screen itself.
    func drop(_ dragged: ItemDrag, on place: Place?) {
        guard let item = items.first(where: { $0.id == dragged.id }) else { return }
        if place == .trash {
            guard item.canEdit else { return refuse() }
            return move(item, .trash)
        }
        let folder: String?
        switch place {
        case .folder(let target):
            guard folders(for: item).contains(target) else { return refuse() }
            folder = target.id
        case .collection(let target):
            guard item.collectionIDs.contains(target.id) else { return refuse() }
            folder = nil
        default: folder = nil
        }
        guard folder != item.folderID else { return }
        guard item.canEdit else { return refuse() }
        move(item, .folder(folder))
    }

    private func refuse() {
        problem = String(spoken: "This item cannot be moved there: folders are open only to items of their own vault that you may edit.")
    }
}

/// A vault an item can be moved to: the personal one when `collection` is nil.
struct Destination: Identifiable, Hashable {
    let collection: Snapshot.Named?
    let name: String
    var id: String { collection?.id ?? "" }
    var icon: String { collection == nil ? "person" : "building.2" }
}

extension AppModel {
    var destinations: [Destination] {
        guard vault?.movesBetweenVaults == true, let snapshot else { return [] }
        return [Destination(collection: nil, name: String(spoken: "Personal"))] + snapshot.organizations.flatMap { organization in
            let own = snapshot.writableCollections(of: organization.id)
            return own.map { Destination(collection: $0, name: own.count == 1 ? organization.name : "\(organization.name): \($0.name)") }
        }
    }

    func destinations(for item: Item) -> [Destination] {
        item.canEdit ? destinations.filter { $0.collection?.id != item.collectionIDs.first } : []
    }
}

/// The same move without dragging; the only way into a folder that is still empty.
struct MoveMenu: View {
    let item: Item
    @Environment(AppModel.self) private var model

    var body: some View {
        let folders = model.folders(for: item)
        if !folders.isEmpty {
            Menu("Move to folder", systemImage: "folder") {
                ForEach(folders) { folder in
                    Button { model.move(item, .folder(folder.id)) } label: {
                        if folder.id == item.folderID { Label { Text(verbatim: folder.name) } icon: { Image(systemName: "checkmark") } } else { Text(verbatim: folder.name) }
                    }
                    .disabled(folder.id == item.folderID)
                }
                if item.folderID != nil { Button("No folder", systemImage: "tray") { model.move(item, .folder(nil)) } }
            }
        }
        let vaults = model.destinations(for: item)
        if !vaults.isEmpty {
            Menu("Move to another vault", systemImage: "arrow.right.arrow.left") {
                ForEach(vaults) { vault in
                    Button { model.move(item, .vault(vault.collection)) } label: { Label { Text(verbatim: vault.name) } icon: { Image(systemName: vault.icon) } }
                }
            }
        }
    }
}

/// A folder or a collection as the home screen shows it.
struct FolderTile: Identifiable {
    let place: Place
    let name: String
    /// Whose it is, where the name alone would not tell.
    let tag: String?
    /// The organization, then the collection a folder is in.
    var path: [String] = []
    let items: [Item]

    var id: Place { place }
    var folder: Snapshot.Named? { if case .folder(let folder) = place { folder } else { nil } }
    var organizationID: String? {
        switch place {
        case .folder(let named), .collection(let named): named.organizationID
        default: nil
        }
    }
}

extension Space {
    var ownsFolders: Bool { self == .all || self == .personal }
}

extension AppModel {
    /// The one vault of the chosen organization: opened as it is, not drawn as a folder of itself.
    private var soleVault: String? {
        guard case .organization(let organization) = space else { return nil }
        let own = snapshot?.collections.filter { $0.organizationID == organization.id } ?? []
        return own.count == 1 ? own[0].id : nil
    }

    /// Items that are in no folder and no collection. A folder that is gone holds nothing.
    var loose: [Item] {
        let known = Set(snapshot?.folders.map(\.id) ?? []), sole = soleVault
        return shown.filter { $0.collectionIDs.allSatisfy { $0 == sole } && !($0.folderID.map(known.contains) ?? false) }
    }

    /// Folders of the chosen space, the ones used most first inside each.
    var folderTiles: [FolderTile] {
        guard let snapshot else { return [] }
        var inside: [String: [Item]] = [:]
        for item in byUse(shown) { for id in item.collectionIDs + [item.folderID].compactMap({ $0 }) { inside[id, default: []].append(item) } }
        func tile(_ place: Place, _ named: Snapshot.Named, _ tag: String?, _ path: [String] = []) -> FolderTile {
            FolderTile(place: place, name: named.name, tag: tag, path: path, items: inside[named.id] ?? [])
        }
        let personal = snapshot.folders.filter { $0.organizationID == nil }.map { tile(.folder($0), $0, nil) }
        let organizations: [Snapshot.Named] = switch space {
        case .all: snapshot.organizations
        case .personal: []
        case .organization(let organization): [organization]
        }
        let sole = soleVault
        let shared = organizations.flatMap { organization in
            let vaults = snapshot.collections.filter { $0.organizationID == organization.id }
            return vaults.flatMap { collection in
                (collection.id == sole ? [] : [vaults.count == 1
                    ? FolderTile(place: .collection(collection), name: organization.name, tag: nil, path: [organization.name], items: inside[collection.id] ?? [])
                    : tile(.collection(collection), collection, space == .all ? organization.name : nil, [organization.name])])
                    + snapshot.folders.filter { $0.collectionID == collection.id }.map { tile(.folder($0), $0, space == .all ? organization.name : vaults.count == 1 ? nil : collection.name, vaults.count == 1 ? [organization.name] : [organization.name, collection.name]) }
            }
        }
        return (space.ownsFolders ? personal : []) + shared
    }
}

struct FolderCell: View {
    let tile: FolderTile
    var targeted = false
    var swaying = false
    @Environment(AppModel.self) private var model

    private static let size = IconShape.size, small: CGFloat = 21, gap: CGFloat = 6

    var body: some View {
        TileCell(title: tile.name, tag: tile.tag) {
            Group {
                if tile.items.count == 1 { ItemIcon(item: tile.items[0], size: Self.small * 2 + Self.gap, flat: true) }
                else {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(Self.small), spacing: Self.gap), count: 2), spacing: Self.gap) {
                        ForEach(tile.items.prefix(4)) { ItemIcon(item: $0, size: Self.small, flat: true) }
                    }
                }
            }
            .padding(Self.gap).frame(width: Self.size, height: Self.size, alignment: .topLeading)
            .overlay { if tile.items.isEmpty { Image(systemName: "folder").font(.title2).foregroundStyle(.tertiary) } }
            .background(targeted ? Theme.accent.opacity(0.45) : .clear, in: .rect(cornerRadius: Self.size * 0.24))
            .background { Lens(corner: Self.size * 0.24) }
            .overlay(alignment: .bottomTrailing) { if model.space == .all, let organization = tile.path.first { Monogram(name: organization, size: 22, flat: true).offset(x: 6, y: 6) } }
            .scaleEffect(targeted ? 1.12 : 1).animation(.easeOut(duration: 0.16), value: targeted)
        }
        .sways(swaying, seed: tile.name.hashValue & 0xff)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Folder \(tile.name)")).accessibilityValue(Text(verbatim: ([tile.items.count.formatted()] + tile.path).joined(separator: ", ")))
    }
}

/// A clear lens: the page is seen through the middle, the light gathers along the edge.
/// Not the system's glass: on a light page it is all but white, and turned, it swells to the box around it, so a swaying folder pulses.
private struct Lens: View {
    let corner: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: corner), dark = scheme == .dark
        shape.fill(.white.opacity(dark ? 0.06 : 0.16))
            .overlay { shape.stroke(.white.opacity(dark ? 0.28 : 0.9), lineWidth: 7).blur(radius: 4).clipShape(shape) }
            .overlay { shape.strokeBorder(LinearGradient(colors: [.white.opacity(dark ? 0.7 : 1), .white.opacity(dark ? 0.12 : 0.5), .white.opacity(dark ? 0.45 : 1)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.8) }
            .background { if !dark { shape.stroke(Color(red: 0.1, green: 0.15, blue: 0.35).opacity(0.22), lineWidth: 1).blur(radius: 1) } }
    }
}

/// The trash as on a desktop, while an item is dragged: what was thrown away looks out of it.
struct TrashZone: View {
    let items: [Item]
    let targeted: Bool

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                HStack(spacing: -7) {
                    ForEach(Array(items.prefix(3).enumerated()), id: \.element.id) { at, item in
                        ItemIcon(item: item, size: 22, flat: true).rotationEffect(.degrees(Double(at - 1) * 14)).offset(y: at == 1 ? -3 : 0)
                    }
                }
                .offset(y: targeted ? -24 : -17)
                Image(systemName: "trash.fill").font(.system(size: 34)).foregroundStyle(targeted ? .white : .red)
            }
            .scaleEffect(targeted ? 1.15 : 1).padding(.top, items.isEmpty ? 0 : 16)
            Text("Move to trash").font(.footnote.weight(.medium)).foregroundStyle(targeted ? .white : .primary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(targeted ? .red : .red.opacity(0.12), in: .rect(cornerRadius: 28))
        .background(Theme.cell, in: .rect(cornerRadius: 28))
        .animation(.easeOut(duration: 0.16), value: targeted).accessibilityHidden(true)
    }
}

/// An open folder over the dimmed home screen. A touch beside the panel closes it; so does an item dragged out.
struct FolderPanel: View {
    let tile: FolderTile
    @Binding var arranging: Bool
    let choose: (Item) -> Void
    let close: () -> Void
    @Environment(AppModel.self) private var model
    @State private var leaving = false

    private static let columns = 4, row: CGFloat = 112, inset: CGFloat = 22

    var body: some View {
        GeometryReader { space in
            let rows = CGFloat((tile.items.count + Self.columns - 1) / Self.columns)
            VStack(spacing: 20) {
                VStack(spacing: 4) {
                    if arranging, let folder = tile.folder, !folder.readOnly { NameField(name: folder.name) { rename(folder.id, $0) } }
                    else { Text(verbatim: tile.name).font(.title.weight(.semibold)).lineLimit(2).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader) }
                    if !tile.path.isEmpty, tile.path != [tile.name] { Label { Text(verbatim: tile.path.joined(separator: " · ")) } icon: { Image(systemName: "building.2") }.font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                }
                Group {
                    if tile.items.isEmpty {
                        ContentUnavailableView("Nothing here", systemImage: "folder").frame(height: 220)
                    } else {
                        ScrollView {
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: Self.columns), spacing: 0) {
                                ForEach(tile.items) { item in ItemTile(item: item, arranging: $arranging, open: choose) }
                            }
                            .environment(\.tileHeight, Self.row)
                            .padding(.horizontal, 14).padding(.top, Self.inset)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        .frame(height: min(rows * Self.row + Self.inset, space.size.height * 0.74))
                    }
                }
                .frame(maxWidth: .infinity).clipShape(.rect(cornerRadius: 34)).glassPlate(in: .rect(cornerRadius: 34))
                .contentShape(.rect).onTapGesture { arranging = false }
                .takesItems(on: tile.place)
            }
            .padding(.horizontal, 16).frame(width: space.size.width, height: space.size.height)
            .contentShape(.rect).onTapGesture(perform: close)
            .takesItems(on: nil) { leaving = $0 }
            .task(id: leaving) {
                guard leaving, (try? await Task.sleep(for: .milliseconds(450))) != nil else { return }
                close()
            }
        }
        .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal).accessibilityAction(.escape, close)
    }

    private func rename(_ id: String, _ name: String) {
        Task { do { try await model.write { try await $0.renameFolder(id, to: name) } } catch { model.problem = describe(error) } }
    }
}

struct PlaceRow: View {
    let place: Place
    let count: Int
    /// A List draws a chevron of its own.
    var chevron = true

    var body: some View {
        NavigationLink { PlaceView(place: place) } label: {
            HStack(spacing: 8) {
                place.title
                Spacer()
                Text(count, format: .number).foregroundStyle(.secondary).monospacedDigit()
                if chevron { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true) }
            }
            .frame(minHeight: 34).contentShape(.rect)
        }
        .buttonStyle(Press()).foregroundStyle(.primary)
    }
}
