import KeywardKit
import KeywardPlugins
import SwiftUI

/// The plugins as the window has them: the hub with the daemon behind it, and where a person stands in each plugin.
@MainActor @Observable final class PluginDesk {
    let hub: PluginHub
    private var trails: [String: PlaceTrail] = [:]
    /// What an action said, for some seconds.
    private(set) var note: Note?
    @ObservationIgnored private var hiding: Task<Void, Never>?

    struct Note: Equatable { let id = UUID(); let text: String; let isRefusal: Bool }

    init(_ source: any PluginSource) {
        hub = PluginHub(source: source, language: Language.current.locale.language.languageCode?.identifier ?? "en")
        hub.onEvent = { [weak self] plugin, event in self?.take(event, of: plugin) }
    }

    func trail(_ plugin: String) -> PlaceTrail { trails[plugin] ?? PlaceTrail() }

    func go(_ plugin: String, _ target: PlaceTarget) { move(plugin) { $0.go(to: target, in: $1) } }
    func up(_ plugin: String) { move(plugin) { $0.up(in: $1) } }
    func back(_ plugin: String) { move(plugin) { $0.back(in: $1) } }

    private func move(_ plugin: String, _ step: (inout PlaceTrail, PluginPlaces) -> Void) {
        guard let places = hub.places[plugin] else { return }
        var trail = trail(plugin)
        step(&trail, places)
        trails[plugin] = trail
    }

    /// Nothing of a closed vault stays.
    func clear() {
        hiding?.cancel()
        (trails, note) = ([:], nil)
    }

    private func take(_ event: ScreenEvent, of plugin: String) {
        switch event {
        case .step(let place, let route):
            go(plugin, .place(place))
            hub.store(plugin, place)?.open(route)
        case .item(let id): go(plugin, .item(id))
        case .toast(let text): say(hub.say(text, of: plugin))
        case .refused(let text): say(hub.say(text, of: plugin), isRefusal: true)
        case .places: move(plugin) { $0.settle(in: $1) }
        }
    }

    func say(_ text: String, isRefusal: Bool = false) {
        note = Note(text: text, isRefusal: isRefusal)
        AccessibilityNotification.Announcement(text).post()
        hiding?.cancel()
        hiding = Task { [weak self] in
            // A refusal has to be read to the end.
            guard (try? await Task.sleep(for: .seconds(isRefusal ? 8 : 4))) != nil else { return }
            self?.note = nil
        }
    }
    func hideNote() { note = nil }
}

/// Until the daemon is spoken to: as on a Mac without one.
struct NoDaemon: PluginSource {
    var states: AsyncStream<PluginsState> { AsyncStream { $0.yield(.absent) } }
    func unlock() async throws {}
    func switchAccount() async throws {}
    func enable(_: String, agreed _: [PluginPermission]) async throws {}
    func screens(of _: String) async throws -> any PluginScreens { throw PluginRefusal("err.pluginOff") }
    func words(of _: String, language _: String) async throws -> JSON { .null }
}

/// Words of a plugin in the language of the window. In a screen its store tells whose they are.
struct Say: View {
    let text: PluginText
    @Environment(ScreenStore.self) private var store
    @Environment(PluginDesk.self) private var plugins

    init(_ text: PluginText) { self.text = text }

    var body: some View { Text(verbatim: plugins.hub.say(text, of: store.plugin)) }
}

/// The pictures plugins name, drawn by the project's own set.
enum PluginIcon {
    static func name(_ icon: String) -> String {
        switch icon {
        case "terminal": "terminal"
        case "plus": "plus"
        case "server": "server.rack"
        case "key": "key"
        case "check": "checkmark"
        case "code": "curlybraces"
        case "map": "map"
        case "refresh", "sync": icon == "sync" ? "arrow.triangle.2.circlepath" : "arrow.clockwise"
        case "lock": "lock"
        case "login": "arrow.right.square"
        case "logout": "rectangle.portrait.and.arrow.right"
        case "desktop": "laptopcomputer"
        case "chevron", "chev": "chevron.right"
        case "folder": "folder"
        case "layers": "square.3.layers.3d"
        case "stack": "square.stack"
        case "clock": "clock"
        case "logs": "doc.text"
        case "trash": "trash"
        case "undo": "arrow.uturn.backward"
        case "edit": "pencil"
        case "pod": "cube"
        case "database": "database"
        case "grid": "square.grid.2x2"
        case "plug": "plug"
        case "globe": "globe"
        case "shield": "shield"
        case "shield-check": "checkmark.shield"
        case "sliders", "tune": "slider.horizontal.3"
        case "identity": "person.text.rectangle"
        case "link": "link"
        case "bolt", "verb": "bolt"
        case "cluster": "nodes"
        case "warn": "exclamationmark.triangle"
        case "close": "xmark"
        case "state": "circle.lefthalf.filled"
        case "policy": "scale"
        case "copy": "doc.on.doc"
        case "vault": "lock.square"
        case "settings": "gearshape"
        case "people": "person.2"
        case "org": "building.2"
        case "mail": "envelope"
        case "person": "person"
        case "info": "info.circle"
        default: "circle.grid.3x3"
        }
    }
}

/// Danger alone has a colour; the rest is told by the sign and the word.
extension PlaceLevel {
    var sign: String {
        switch self {
        case .critical: "exclamationmark.circle.fill"
        case .action: "exclamationmark.lock"
        case .warning: "exclamationmark.triangle"
        case .healthy: "checkmark.circle"
        default: "questionmark.circle"
        }
    }
    @MainActor var ink: Color { self == .critical ? Theme.rose : self == .action || self == .warning ? Theme.text : Theme.dim }
}

extension Tone {
    var sign: String? {
        switch self {
        case .ok: "checkmark"
        case .warn: "exclamationmark.triangle"
        case .bad: "exclamationmark.circle.fill"
        default: nil
        }
    }
    @MainActor var ink: Color {
        switch self {
        case .bad: Theme.rose
        case .accent: Theme.accent
        case .warn: Theme.text
        default: Theme.dim
        }
    }
}

struct LevelMark: View {
    let level: PlaceLevel
    var text: String?

    var body: some View {
        HStack(spacing: 4) {
            Image(decorative: level.sign)
            if let text { Text(verbatim: text).lineLimit(1) }
        }
        .font(.kwSmall).foregroundStyle(level.ink)
    }
}
