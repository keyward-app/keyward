import KeywardKit
import SwiftUI

enum Space: Hashable {
    case all, personal, organization(Snapshot.Named)

    static let personalID = "personal"

    var id: String? {
        switch self {
        case .all: nil
        case .personal: Self.personalID
        case .organization(let organization): organization.id
        }
    }
}

enum Place: Hashable {
    case all, folder(Snapshot.Named), collection(Snapshot.Named), trash

    var title: Text {
        switch self {
        case .all: Text("All items")
        case .folder(let v), .collection(let v): Text(verbatim: v.name)
        case .trash: Text("Trash")
        }
    }

    @MainActor func items(_ model: AppModel) -> [Item] {
        switch self {
        case .all: model.shown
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

/// A folder or a collection as the home screen shows it.
struct FolderTile: Identifiable {
    let place: Place
    let name: String
    /// Whose it is, where the name alone would not tell.
    let tag: String?
    let items: [Item]

    var id: Place { place }
    var folder: Snapshot.Named? { if case .folder(let folder) = place { folder } else { nil } }
}

extension AppModel {
    /// Folders of the chosen space, the ones used most first inside each.
    var folderTiles: [FolderTile] {
        guard let snapshot else { return [] }
        var inside: [String: [Item]] = [:]
        for item in byUse(shown) { for id in item.collectionIDs + [item.folderID].compactMap({ $0 }) { inside[id, default: []].append(item) } }
        func tile(_ place: Place, _ named: Snapshot.Named, _ tag: String?) -> FolderTile {
            FolderTile(place: place, name: named.name, tag: tag, items: inside[named.id] ?? [])
        }
        let personal = snapshot.folders.filter { $0.organizationID == nil }.map { tile(.folder($0), $0, nil) }
        let organizations: [Snapshot.Named] = switch space {
        case .all: snapshot.organizations
        case .personal: []
        case .organization(let organization): [organization]
        }
        let shared = organizations.flatMap { organization in
            snapshot.collections.filter { $0.organizationID == organization.id }.flatMap { collection in
                [tile(.collection(collection), collection, space == .all ? organization.name : nil)]
                    + snapshot.folders.filter { $0.collectionID == collection.id }.map { tile(.folder($0), $0, collection.name) }
            }
        }
        return (space == .all || space == .personal ? personal : []) + shared
    }
}

struct FolderCell: View {
    let tile: FolderTile

    private static let size: CGFloat = 62, small: CGFloat = 22, gap: CGFloat = 6

    var body: some View {
        TileCell(title: tile.name, tag: tile.tag) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(Self.small), spacing: Self.gap), count: 2), spacing: Self.gap) {
                ForEach(tile.items.prefix(4)) { ItemIcon(item: $0, size: Self.small, flat: true) }
            }
            .padding(Self.gap).frame(width: Self.size, height: Self.size, alignment: .topLeading)
            .overlay { if tile.items.isEmpty { Image(systemName: "folder").font(.title2).foregroundStyle(.tertiary) } }
            .background(Theme.cell, in: .rect(cornerRadius: Self.size * 0.24)).tileShadow()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Folder \(tile.name)")).accessibilityValue(Text(tile.items.count, format: .number))
    }
}

/// An open folder over the dimmed home screen. A touch beside the panel closes it.
struct FolderPanel: View {
    let tile: FolderTile
    let close: () -> Void

    private static let columns = 4, row: CGFloat = 104, inset: CGFloat = 16

    var body: some View {
        GeometryReader { space in
            let rows = CGFloat((tile.items.count + Self.columns - 1) / Self.columns)
            VStack(spacing: 14) {
                VStack(spacing: 2) {
                    Text(verbatim: tile.name).font(.title.weight(.semibold)).lineLimit(2).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
                    if let tag = tile.tag { Text(verbatim: tag).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                }
                Group {
                    if tile.items.isEmpty {
                        ContentUnavailableView("Nothing here", systemImage: "folder").frame(height: 220)
                    } else {
                        ScrollView {
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: Self.columns), spacing: 0) {
                                ForEach(tile.items) { item in NavigationLink(value: item.id) { ItemCell(item: item) }.buttonStyle(Press()) }
                            }
                            .padding(.horizontal, 8).padding(.top, Self.inset)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        .frame(height: min(rows * Self.row + Self.inset, space.size.height * 0.74))
                    }
                }
                .frame(maxWidth: .infinity).background(Theme.cell.opacity(0.72), in: .rect(cornerRadius: 34)).clipShape(.rect(cornerRadius: 34))
                .contentShape(.rect).onTapGesture {}
            }
            .padding(.horizontal, 16).frame(width: space.size.width, height: space.size.height)
            .contentShape(.rect).onTapGesture(perform: close)
        }
        .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal).accessibilityAction(.escape, close)
    }
}

struct PlaceRow: View {
    let place: Place
    let count: Int

    var body: some View {
        NavigationLink(value: place) {
            HStack(spacing: 8) {
                place.title
                Spacer()
                Text(count, format: .number).foregroundStyle(.secondary).monospacedDigit()
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .frame(minHeight: 34).contentShape(.rect)
        }
        .buttonStyle(Press()).foregroundStyle(.primary)
    }
}
