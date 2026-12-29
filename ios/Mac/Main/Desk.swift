import KeywardKit
import SwiftUI

/// What the window shows. One for the app, so that the menu bar can turn to it too.
@MainActor @Observable final class Desk {
    /// The height the traffic lights take at the top of the window.
    static let strip: CGFloat = 38
    static let least: CGFloat = 260, most: CGFloat = 480
    /// Below this width the sidebar comes over the panels.
    static let narrow: CGFloat = 1000

    enum Section: Hashable { case all, favorites, codes, passkeys, files, place(Place), folders, trash, settings }

    var section = Section.all { didSet { if section != oldValue { item = nil; query = ""; aside = false } } }
    /// Of the open item.
    var item: String?
    var query = ""
    /// The sidebar over a narrow window.
    var aside = false
    var new: EditorSeed?
    /// Grows with every call for the search field.
    private(set) var finds = 0
    var listWidth = Shared.defaults.object(forKey: "listWidth") as? Double ?? 320 {
        didSet { Shared.defaults.set(listWidth, forKey: "listWidth") }
    }

    /// Nothing of a closed vault stays, what was typed into the search included.
    func clear() { (section, item, query, aside, new) = (.all, nil, "", false, nil) }

    func find() {
        if section.place == nil, section != .favorites { section = .all }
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

    var title: Text {
        switch self {
        case .all: Text("All items")
        case .favorites: Text("Favorites")
        case .codes: Text("Codes")
        case .passkeys: Text("Passkeys")
        case .files: Text("Files")
        case .place(let place): place.title
        case .folders: Text("Folders")
        case .trash: Text("Trash")
        case .settings: Text("Settings")
        }
    }

    var icon: String? {
        switch self {
        case .all: "square.3.layers.3d"
        case .favorites: "star"
        case .codes: "clock"
        case .passkeys: "person.badge.key"
        case .files: "paperclip"
        case .trash: "trash"
        case .settings: "gearshape"
        case .place, .folders: nil
        }
    }
}
