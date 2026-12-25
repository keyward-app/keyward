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
    case all, loose, kind(ItemKind), folder(Snapshot.Named), collection(Snapshot.Named), trash

    var title: Text {
        switch self {
        case .all: Text("All items")
        case .loose: Text("No folder")
        case .kind(let kind): Text(kind.plural)
        case .folder(let v), .collection(let v): Text(verbatim: v.name)
        case .trash: Text("Trash")
        }
    }

    var icon: String {
        switch self {
        case .all: "list.bullet"
        case .loose: "tray"
        case .kind(let kind): kind.icon
        case .folder: "folder"
        case .collection: "square.3.layers.3d"
        case .trash: "trash"
        }
    }

    @MainActor func items(_ model: AppModel) -> [Item] {
        switch self {
        case .all: model.shown
        case .loose: model.shown.filter { $0.folderID == nil && $0.collectionIDs.isEmpty }
        case .kind(let kind): model.shown.filter { $0.kind == kind }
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
        case .all, .kind:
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

/// Folders of the chosen space; everything together goes by its owner.
struct FolderList: View {
    @Binding var edit: FolderEdit?
    @Environment(AppModel.self) private var model

    var body: some View {
        let space = model.space, snapshot = model.snapshot, counts = counts
        List {
            if space == .all || space == .personal {
                Section {
                    ForEach(snapshot?.folders.filter { $0.organizationID == nil } ?? []) { folder in
                        PlaceRow(place: .folder(folder), count: counts[folder.id] ?? 0)
                            .contextMenu { FolderMenu(folder: folder, edit: $edit) }
                    }
                    let loose = Place.loose.items(model).count
                    if loose > 0 { PlaceRow(place: .loose, count: loose) }
                    Button { edit = .create } label: { Label("New folder", systemImage: "folder.badge.plus") }
                } header: { if space == .all, snapshot?.organizations.isEmpty == false { Text("Personal") } }
            }
            ForEach(organizations(space, snapshot)) { organization in
                Section {
                    ForEach(snapshot?.collections.filter { $0.organizationID == organization.id } ?? []) { collection in
                        PlaceRow(place: .collection(collection), count: counts[collection.id] ?? 0)
                        ForEach(snapshot?.folders.filter { $0.collectionID == collection.id } ?? []) { folder in
                            PlaceRow(place: .folder(folder), count: counts[folder.id] ?? 0).padding(.leading, 24)
                                .contextMenu { FolderMenu(folder: folder, edit: $edit) }
                        }
                    }
                } header: { if space == .all { Text(verbatim: organization.name) } }
            }
        }
    }

    private func organizations(_ space: Space, _ snapshot: Snapshot?) -> [Snapshot.Named] {
        switch space {
        case .all: snapshot?.organizations ?? []
        case .personal: []
        case .organization(let organization): [organization]
        }
    }

    private var counts: [String: Int] {
        var counts: [String: Int] = [:]
        for item in model.shown { for id in item.collectionIDs + [item.folderID].compactMap({ $0 }) { counts[id, default: 0] += 1 } }
        return counts
    }
}

struct TypeList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let items = model.shown
        List {
            Section {
                PlaceRow(place: .all, count: items.count)
                ForEach(ItemKind.allCases, id: \.self) { kind in PlaceRow(place: .kind(kind), count: items.count { $0.kind == kind }) }
            }
            Section { PlaceRow(place: .trash, count: model.trash.count) }
        }
    }
}

struct PlaceRow: View {
    let place: Place
    let count: Int

    var body: some View {
        NavigationLink(value: place) {
            HStack {
                Label { place.title.lineLimit(2) } icon: { Image(systemName: place.icon).foregroundStyle(Theme.accent) }
                Spacer()
                Text(count, format: .number).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }
}
