import KeywardDesk
import KeywardKit
import SwiftUI

/// What the window shows. One for the app, so that the menu bar can turn to it too.
@MainActor @Observable final class Desk {
    enum Section: Hashable { case all, favorites, codes, passkeys, files, safety, security(SecurityReason), place(Place), folders, plugins, plugin(String), trash, settings }

    var section = Section.all { didSet { if section != oldValue { item = nil; beside = nil; query = "" } } }
    /// Of the open item.
    var item: String?
    /// The screen that a link of the middle column has opened.
    private(set) var beside: Beside?
    var query = ""
    var new: EditorSeed?
    /// The copies being merged.
    var merging: MergeSeed?
    /// The generator is over the window, open vault or not.
    var generates = false
    /// The item whose map of relations is open.
    var mapped: MapSeed?
    let safety = Safety()
    let plugins: PluginDesk
    /// Grows with every call for the search field.
    private(set) var finds = 0

    init(plugins: PluginDesk) { self.plugins = plugins }

    struct MapSeed: Identifiable { let id: String }
    struct Beside { let id: UUID; let screen: AnyView }

    /// What the last column shows: another value is another screen.
    var open: String? { item ?? beside?.id.uuidString }

    func show(_ screen: some View, _ id: UUID) { beside = Beside(id: id, screen: AnyView(screen)) }

    /// Nothing of a closed vault stays, what was typed into the search included.
    func clear() {
        (section, item, beside, query, new, merging, mapped) = (.all, nil, nil, "", nil, nil, nil)
        plugins.clear()
    }

    func merge(_ id: String) { if let group = safety.health?.mergeGroup(of: id), group.count > 1 { merging = MergeSeed(group: group) } }

    func find() {
        if [.codes, .folders, .settings, .plugins].contains(section) || section.plugin != nil { section = .all }
        finds += 1
    }

    func add(_ kind: ItemKind, _ model: AppModel) {
        new = ((section.place ?? .all).draft(kind, model) ?? Place.all.draft(kind, model)).map { EditorSeed(draft: $0) }
    }

    /// The rows of the list panel; nil for a section that is a screen of its own.
    func items(_ model: AppModel) -> [Item]? {
        let all: [Item]
        switch section {
        case .all: all = model.shown
        case .favorites: all = model.shown.filter(\.isFavorite)
        case .place(let place): all = place.items(model)
        // In an order of their own: what belongs together stands together.
        case .security(let reason):
            let list = safety.board(model)?.list(reason) ?? []
            return query.isEmpty ? list : list.filter { $0.matches(query) }
        // All that needs a look, by its reasons.
        case .safety:
            #if DEBUG
            let list = safety.board(model)?.groups.flatMap(\.items) ?? []
            return query.isEmpty ? list : list.filter { $0.matches(query) }
            #else
            return nil
            #endif
        default: return nil
        }
        return (query.isEmpty ? all : all.filter { $0.matches(query) }).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func step(_ by: Int, _ model: AppModel) {
        guard let rows = items(model), !rows.isEmpty else { return }
        let at = rows.firstIndex { $0.id == item }
        item = rows[at.map { min(max($0 + by, 0), rows.count - 1) } ?? (by > 0 ? 0 : rows.count - 1)].id
    }
}

extension Desk.Section {
    var place: Place? {
        switch self {
        case .all: .all
        case .place(let place): place
        default: nil
        }
    }

    var plugin: String? { if case .plugin(let id) = self { id } else { nil } }

    var isSafety: Bool {
        switch self {
        case .safety, .security: true
        default: false
        }
    }

    var title: Text {
        switch self {
        case .all: Text("All items")
        case .favorites: Text("Favorites")
        case .codes: Text("Codes")
        case .passkeys: Text("Passkeys")
        case .files: Text("Files")
        case .safety: Text("Security")
        case .security(let reason): reason.title.text
        case .place(let place): place.title
        case .folders: Text("Folders")
        case .plugins: Text("Plugins")
        // The sidebar says its name, which comes with the plugin.
        case .plugin(let id): Text(verbatim: id)
        case .trash: Text("Trash")
        case .settings: Text("Settings")
        }
    }

    var short: Text { if case .security(let reason) = self { reason.short.text } else { title } }

    var icon: String? {
        switch self {
        case .all: "square.3.layers.3d"
        case .favorites: "star"
        case .codes: "clock"
        case .passkeys: "person.badge.key"
        case .files: "paperclip"
        case .safety: "shield"
        case .security(let reason): reason.icon
        case .trash: "trash"
        case .settings: "gearshape"
        case .plugins: "plug"
        case .place, .folders, .plugin: nil
        }
    }
}
