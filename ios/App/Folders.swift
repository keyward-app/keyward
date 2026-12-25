import KeywardKit
import SwiftUI

enum Place: Hashable {
    case all, folder(Snapshot.Named), collection(Snapshot.Named), trash

    var id: String? {
        switch self {
        case .folder(let v), .collection(let v): v.id
        case .all, .trash: nil
        }
    }

    var title: Text {
        switch self {
        case .all: Text("All items")
        case .folder(let v), .collection(let v): Text(verbatim: v.name)
        case .trash: Text("Trash")
        }
    }

    @MainActor func items(_ model: AppModel) -> [Item] {
        switch self {
        case .all: model.items
        case .folder(let folder): model.items.filter { $0.folderID == folder.id }
        case .collection(let collection): model.items.filter { $0.collectionIDs.contains(collection.id) }
        case .trash: model.trash
        }
    }

    /// A new item that lands in this place.
    func draft(_ kind: ItemKind) -> ItemDraft {
        switch self {
        case .collection(let c): return ItemDraft(new: kind, organizationID: c.organizationID, collectionIDs: [c.id])
        case .folder(let f):
            var draft = ItemDraft(new: kind, organizationID: f.organizationID, collectionIDs: f.collectionID.map { [$0] } ?? [])
            draft.folderID = f.id
            return draft
        case .all, .trash: return ItemDraft(new: kind)
        }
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

/// Every folder and collection on one sheet, to pick one or keep them in order.
struct PlacePicker: View {
    let current: Place
    let pick: (Place) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var edit: FolderEdit?

    private struct Group: Identifiable {
        let id: String
        let title: Text
        let places: [Place]
    }

    private var groups: [Group] {
        guard let snapshot = model.snapshot else { return [] }
        func fits(_ v: Snapshot.Named) -> Bool { query.isEmpty || v.name.localizedStandardContains(query) }
        let own = Group(id: "", title: Text("Folders"), places: snapshot.folders.filter { $0.collectionID == nil && fits($0) }.map(Place.folder))
        let shared = snapshot.organizations.map { organization in
            let collections = snapshot.collections.filter { $0.organizationID == organization.id }
            let ids = Set(collections.map(\.id))
            let folders = snapshot.folders.filter { $0.collectionID.map(ids.contains) ?? false }
            return Group(id: organization.id, title: Text(verbatim: organization.name),
                         places: collections.filter(fits).map(Place.collection) + folders.filter(fits).map(Place.folder))
        }
        return ([own] + shared).filter { !$0.places.isEmpty }
    }

    var body: some View {
        let groups = groups, counts = model.placeCounts
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(groups) { group in
                        group.title.font(.footnote.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 4).padding(.top, 10)
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 8) {
                            ForEach(group.places, id: \.self) { tile($0, counts[$0.id ?? ""] ?? 0) }
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 16)
            }
            .overlay {
                if groups.isEmpty {
                    if query.isEmpty { ContentUnavailableView("No folders yet", systemImage: "folder") } else { ContentUnavailableView.search(text: query) }
                }
            }
            .page().spokenTitle("Folders").navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Folder or collection")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button { edit = .create } label: { Image(systemName: "folder.badge.plus") }.accessibilityLabel(Text("New folder"))
                }
            }
            .folderEditing($edit)
        }
    }

    private func tile(_ place: Place, _ count: Int) -> some View {
        let on = place == current
        return Button { pick(place); dismiss() } label: {
            HStack(spacing: 8) {
                place.title.font(.subheadline.weight(.medium)).lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Text(count, format: .number).font(.footnote).monospacedDigit().opacity(0.6)
            }
            .foregroundStyle(on ? Color(.systemBackground) : .primary)
            .padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 52)
            .background(on ? Color.primary : Theme.cell, in: .rect(cornerRadius: Theme.control)).contentShape(.rect)
        }
        .buttonStyle(Press()).accessibilityAddTraits(on ? .isSelected : [])
        .contextMenu { if case .folder(let folder) = place { FolderMenu(folder: folder, edit: $edit) } }
    }
}
