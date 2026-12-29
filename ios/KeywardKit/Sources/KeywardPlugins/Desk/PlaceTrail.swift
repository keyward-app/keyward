import KeywardKit

/// A row of the column of places.
public enum PlaceRow: Hashable, Sendable {
    case place(PluginPlace, sub: PluginText?)
    case item(id: String, sub: PluginText?)
    case heading(PluginText)
    case gap
    case unsupported(Unsupported)
}

/// A verb and what it does on one target.
public struct TargetVerb: Hashable, Sendable, Identifiable {
    public let verb: PluginVerb
    public let action: ScreenAction
    public var id: String { verb.id }
}

extension PluginPlaces {
    public func place(_ id: String) -> PluginPlace? { id.isEmpty ? root : places.first { $0.id == id } }

    /// From the root to the place itself; empty for one that is not declared.
    public func path(to id: String) -> [PluginPlace] {
        var out: [PluginPlace] = [], at: String? = id
        while let id = at, let place = place(id), out.count <= places.count {
            out.insert(place, at: 0)
            at = place.parent
        }
        return out
    }

    /// The rows it declares, else the places that live in it.
    public func rows(under id: String) -> [PlaceRow] {
        guard let place = place(id) else { return [] }
        if place.kids.isEmpty { return places.filter { $0.parent == id }.map { .place($0, sub: nil) } }
        return place.kids.compactMap { kid in
            switch kid {
            case .place(let id, let sub): self.place(id).map { .place($0, sub: sub) }
            case .item(let id, let sub): .item(id: id, sub: sub)
            case .heading(let title): .heading(title)
            case .gap: .gap
            case .unsupported(let what): .unsupported(what)
            }
        }
    }

    /// In the order they are declared.
    public func verbs(on target: PlaceTarget) -> [TargetVerb] {
        verbs.compactMap { verb in verb.uses.first { $0.on == target }.map { TargetVerb(verb: verb, action: $0.action) } }
    }
}

/// Where the window stands in a plugin: whose rows the middle column has, and what the last one shows.
public struct PlaceTrail: Hashable, Sendable {
    private struct Step: Hashable, Sendable { var column: [String], open: PlaceTarget }
    /// From the root down, so that something is left to return to when the plugin drops a place.
    private var now = Step(column: [""], open: .place(""))
    private var past: [Step] = []
    private var openPath = [""]
    private static let most = 50

    public init() {}

    public var column: String { now.column.last ?? "" }
    public var open: PlaceTarget { now.open }
    public var canGoUp: Bool { now.column.count > 1 }
    public var canGoBack: Bool { !past.isEmpty }

    public mutating func go(to target: PlaceTarget, in places: PluginPlaces) {
        guard target != now.open else { return }
        let was = now
        if case .place(let id) = target {
            let path = places.path(to: id).map(\.id)
            guard !path.isEmpty else { return }
            openPath = path
            // One with rows of its own takes the column; another stands among the rows of the place above it.
            now.column = path.count == 1 || !places.rows(under: id).isEmpty ? path : Array(path.dropLast())
        }
        now.open = target
        remember(was)
    }

    /// To the column above, with the place just left chosen in it.
    public mutating func up(in places: PluginPlaces) {
        guard canGoUp else { return }
        let was = now, left = now.column.removeLast()
        (now.open, openPath) = (.place(left), was.column)
        remember(was)
        settle(in: places)
    }

    public mutating func back(in places: PluginPlaces) {
        guard let step = past.popLast() else { return }
        now = step
        if case .place(let id) = step.open { openPath = places.path(to: id).map(\.id) }
        settle(in: places)
    }

    /// The plugin declared its places anew: where one is gone, the nearest above it stands.
    public mutating func settle(in places: PluginPlaces) {
        while now.column.count > 1, places.place(column) == nil { now.column.removeLast() }
        if now.column.isEmpty { now.column = [""] }
        if case .place(let id) = now.open, places.place(id) == nil { now.open = .place(openPath.last { places.place($0) != nil } ?? column) }
    }

    private mutating func remember(_ step: Step) {
        past.append(step)
        if past.count > Self.most { past.removeFirst() }
    }
}
