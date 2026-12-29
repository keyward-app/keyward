import Foundation
import KeywardKit

/// How a place stands, the worst first. A word this app does not know counts as unknown.
public struct PlaceLevel: OpenWord, Comparable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let critical = PlaceLevel(rawValue: "critical"), action = PlaceLevel(rawValue: "action"),
        warning = PlaceLevel(rawValue: "warning"), healthy = PlaceLevel(rawValue: "healthy"), unknown = PlaceLevel(rawValue: "unknown")
    private static let order: [PlaceLevel] = [.critical, .action, .warning, .healthy]
    private var rank: Int { Self.order.firstIndex(of: self) ?? Self.order.count }
    public static func < (a: Self, b: Self) -> Bool { a.rank < b.rank }
    /// Worth a mark on a map: critical, action or warning.
    public var isLoud: Bool { rank < 3 }

    public static func worst(of levels: some Sequence<PlaceLevel>) -> PlaceLevel { levels.min() ?? .unknown }
}

/// A line's kind: its weight and dash. The last six are the vault's own maps' and no plugin sends them.
public struct EdgeKind: OpenWord {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let `in` = EdgeKind(rawValue: "in"), svc = EdgeKind(rawValue: "svc"), token = EdgeKind(rawValue: "token"),
        route = EdgeKind(rawValue: "route"), refused = EdgeKind(rawValue: "refused")
    public static let manage = EdgeKind(rawValue: "manage"), edit = EdgeKind(rawValue: "edit"), read = EdgeKind(rawValue: "read"),
        hidden = EdgeKind(rawValue: "hidden"), invite = EdgeKind(rawValue: "invite")
}

/// What a search finds a place among.
public struct FindGroup: OpenWord {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let hosts = FindGroup(rawValue: "hosts"), clusters = FindGroup(rawValue: "clusters")
}

/// A level and its words.
public struct PlaceMark: Codable, Hashable, Sendable {
    public let level: PlaceLevel
    public let text: PluginText
}

/// One of the plugin's places, or a vault item, by id.
public enum PlaceTarget: Codable, Hashable, Sendable {
    case place(String)
    case item(String)

    private enum Keys: String, CodingKey { case place, item }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        if let id = try c.decodeIfPresent(String.self, forKey: .place) { self = .place(id) } else { self = .item(try c.decode(String.self, forKey: .item)) }
    }
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        switch self {
        case .place(let id): try c.encode(id, forKey: .place)
        case .item(let id): try c.encode(id, forKey: .item)
        }
    }
}

/// A row under a place.
public enum PlaceKid: Codable, Hashable, Sendable {
    /// `sub` replaces the target's own second line here.
    case place(id: String, sub: PluginText?)
    case item(id: String, sub: PluginText?)
    /// A caption over the rows that follow.
    case heading(PluginText)
    /// A breath between kinds of rows.
    case gap
    case unsupported(Unsupported)

    private enum Keys: String, CodingKey { case id, sub, title }
    public init(from decoder: any Decoder) throws {
        self = try tagged(decoder, unsupported: Self.unsupported) { type in
            let c = try decoder.container(keyedBy: Keys.self)
            return switch type {
            case "place": .place(id: try c.decode(String.self, forKey: .id), sub: try c.decodeIfPresent(PluginText.self, forKey: .sub))
            case "item": .item(id: try c.decode(String.self, forKey: .id), sub: try c.decodeIfPresent(PluginText.self, forKey: .sub))
            case "heading": .heading(try c.decode(PluginText.self, forKey: .title))
            case "gap": .gap
            default: nil
            }
        }
    }
    public func encode(to encoder: any Encoder) throws {
        if case .unsupported(let v) = self { return try v.raw.encode(to: encoder) }
        var c = encoder.container(keyedBy: Keys.self)
        switch self {
        case .place(let id, let sub): try encoder.tag("place"); try c.encode(id, forKey: .id); try c.encodeIfPresent(sub, forKey: .sub)
        case .item(let id, let sub): try encoder.tag("item"); try c.encode(id, forKey: .id); try c.encodeIfPresent(sub, forKey: .sub)
        case .heading(let title): try encoder.tag("heading"); try c.encode(title, forKey: .title)
        case .gap: try encoder.tag("gap")
        case .unsupported: break
        }
    }
}

public struct PlaceFind: Codable, Hashable, Sendable {
    public let group: FindGroup
    public let kind: String
    public let words: String
}

/// A line from a place to a vault item: a host takes this key.
public struct PlaceLine: Codable, Hashable, Sendable {
    public var from: String
    public let item: String
    public let kind: EdgeKind
    /// Critical or warning, where the line's colour repeats a mark.
    public let level: PlaceLevel?
    public let words: PluginText
    public let short: PluginText
}

/// What the plugin found about a vault item.
public struct ItemMark: Codable, Hashable, Sendable {
    public let item: String
    public let level: PlaceLevel
    public let why: PluginText
    public let short: PluginText
}

/// One block of a place's page.
public enum PlaceBlock: Codable, Hashable, Sendable {
    case field(Field)
    /// A line to a place or an item; its title is the target's name unless given.
    case ref(Ref)
    case finding(Finding)
    case para(PluginText)
    /// The door to the plugin's map.
    case mapDoor(title: PluginText, sub: PluginText)
    case unsupported(Unsupported)

    public struct Field: Codable, Hashable, Sendable {
        public let label: PluginText
        public let value: PluginText
        @Omitted public var mono: Bool
        public let mark: PlaceMark?
    }
    public struct Ref: Codable, Hashable, Sendable {
        public let to: PlaceTarget
        public let title: PluginText?
        public let context: PluginText?
        public let mark: PlaceMark?
        @Omitted public var mono: Bool
    }
    public struct Finding: Codable, Hashable, Sendable {
        public let level: PlaceLevel
        public let title: PluginText
        public let sub: PluginText?
        public let to: PlaceTarget?
    }

    private enum Keys: String, CodingKey { case text, title, sub }
    public init(from decoder: any Decoder) throws {
        self = try tagged(decoder, unsupported: Self.unsupported) { type in
            let c = try decoder.container(keyedBy: Keys.self)
            return switch type {
            case "field": .field(try Field(from: decoder))
            case "ref": .ref(try Ref(from: decoder))
            case "finding": .finding(try Finding(from: decoder))
            case "para": .para(try c.decode(PluginText.self, forKey: .text))
            case "map_door": .mapDoor(title: try c.decode(PluginText.self, forKey: .title), sub: try c.decode(PluginText.self, forKey: .sub))
            default: nil
            }
        }
    }
    public func encode(to encoder: any Encoder) throws {
        if case .unsupported(let v) = self { return try v.raw.encode(to: encoder) }
        var c = encoder.container(keyedBy: Keys.self)
        switch self {
        case .field(let v): try encoder.tag("field"); try v.encode(to: encoder)
        case .ref(let v): try encoder.tag("ref"); try v.encode(to: encoder)
        case .finding(let v): try encoder.tag("finding"); try v.encode(to: encoder)
        case .para(let v): try encoder.tag("para"); try c.encode(v, forKey: .text)
        case .mapDoor(let title, let sub): try encoder.tag("map_door"); try c.encode(title, forKey: .title); try c.encode(sub, forKey: .sub)
        case .unsupported: break
        }
    }
}

public struct PlaceSection: Codable, Hashable, Sendable {
    public let title: PluginText
    public let count: Int?
    public let blocks: [PlaceBlock]
}

/// A place's page. The head (tile, name, home, level) is the app's.
public struct PlaceDoc: Codable, Hashable, Sendable {
    public let what: PluginText?
    /// The state in the head, over the place's own `why`.
    public let state: PlaceMark?
    /// Verbs by id.
    public var primary: String?
    @Omitted public var more: [String]
    /// Offer the plugin's map beside the verbs.
    @Omitted public var map: Bool
    public let sections: [PlaceSection]
    public let note: PluginText?
}

public struct PluginPlace: Codable, Hashable, Sendable, Identifiable {
    /// Unique in the plugin; empty for its root.
    public var id: String
    /// Empty: under the root. `nil` for the root itself.
    public var parent: String?
    public let slug: String?
    public let icon: String
    public let title: PluginText
    /// The shorter name for a row whose column says the rest.
    public let rowTitle: PluginText?
    public let subtitle: PluginText?
    public let count: Int?
    public let level: PlaceLevel
    /// Why it stands at its level, and the same in a word.
    public let why: PluginText?
    public let short: PluginText?
    @Omitted public var mono: Bool
    @Omitted public var subMono: Bool
    /// Its rows carry a second line worth reading.
    @Omitted public var wide: Bool
    /// The tile's colour, for the root.
    public let hue: String?
    @Omitted public var kids: [PlaceKid]
    public let find: PlaceFind?
    /// The row is the plugin's map, not a place with rows.
    @Omitted public var map: Bool
    public var page: PlaceDoc?
    /// The route of the screen it opens.
    public var screen: String?
    /// The screen stands at once, with no page before it.
    @Omitted public var direct: Bool

    private enum CodingKeys: String, CodingKey {
        case id, parent, slug, icon, title, rowTitle = "row_title", subtitle, count, level, why, short, mono, subMono = "sub_mono",
            wide, hue, kids, find, map, page, screen, direct
    }
}

/// Where a verb applies, and what it does there.
public struct VerbUse: Codable, Hashable, Sendable {
    public let on: PlaceTarget
    public let action: ScreenAction
}

/// A step of a verb's preview, written as an array of two.
public struct VerbStep: Codable, Hashable, Sendable {
    public let title: PluginText
    public let sub: PluginText
    public init(from decoder: any Decoder) throws {
        var c = try decoder.unkeyedContainer()
        title = try c.decode(PluginText.self)
        sub = try c.decode(PluginText.self)
    }
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(title)
        try c.encode(sub)
    }
}

/// What will happen, before it does.
public struct VerbPreview: Codable, Hashable, Sendable {
    public let lede: PluginText
    @Omitted public var steps: [VerbStep]
    public let go: PluginText
    public let note: PluginText?
    @Omitted public var danger: Bool
}

public struct PluginVerb: Codable, Hashable, Sendable, Identifiable {
    /// The word a person types.
    public let id: String
    public let name: PluginText
    public let icon: String?
    public var uses: [VerbUse]
    public let preview: VerbPreview
}

/// The plugin's map: points in lanes and the lines between them.
public struct Topology: Codable, Hashable, Sendable {
    public struct Point: Codable, Hashable, Sendable {
        public let at: PlaceTarget
        public var lane: Int
    }
    public struct Edge: Codable, Hashable, Sendable {
        public let a: PlaceTarget
        public let b: PlaceTarget
        public let kind: EdgeKind
        public let level: PlaceLevel?
        public let words: PluginText
        /// Its words stand on the line always.
        @Omitted public var chip: Bool
    }
    public struct Finding: Codable, Hashable, Sendable {
        public let level: PlaceLevel
        public let text: PluginText
        public let focus: PlaceTarget
    }
    public struct Legend: Codable, Hashable, Sendable {
        public let kind: EdgeKind
        public let level: PlaceLevel?
        public let text: PluginText
    }
    public let title: PluginText
    /// Where it is of, in words.
    public let place: PluginText
    public let lanes: [PluginText]
    /// The lane spread evenly.
    public let pivot: Int
    public var points: [Point]
    public let edges: [Edge]
    @Omitted public var findings: [Finding]
    @Omitted public var legend: [Legend]
}

/// Everything a plugin adds to the app.
public struct PluginPlaces: Codable, Hashable, Sendable {
    public var root: PluginPlace
    @Omitted public var places: [PluginPlace]
    @Omitted public var marks: [ItemMark]
    @Omitted public var lines: [PlaceLine]
    @Omitted public var verbs: [PluginVerb]
    public var topology: Topology?
    public let refreshMs: UInt64?
    /// The route of the plugin's own settings.
    public let settings: String?
    private enum CodingKeys: String, CodingKey { case root, places, marks, lines, verbs, topology, refreshMs = "refresh_ms", settings }

    /// The root first, then the rest.
    public var all: [PluginPlace] { [root] + places }

    /// Which place each route opens: a reply's `go` to one of them steps to that place.
    public var screens: [String: String] {
        Dictionary(all.compactMap { p in p.screen.map { ($0, p.id) } }) { first, _ in first }
    }
}

/// A declaration that does not hold together, in the plugin author's words: ids and routes, no secrets.
public struct PlacesFault: Error, Hashable, Sendable, CustomStringConvertible {
    public let description: String
}

extension PluginPlaces {
    /// The checks of `Places::check` in Rust, for a plugin that did not run them.
    public func check() throws {
        func ensure(_ holds: Bool, _ what: @autoclosure () -> String) throws { if !holds { throw PlacesFault(description: what()) } }
        try ensure(root.id.isEmpty && root.parent == nil, "the root place has an id or a parent")
        var parents: [String: String] = [:]
        for p in places {
            try ensure(!p.id.isEmpty, "a place under the root has no id")
            guard let parent = p.parent else { throw PlacesFault(description: "the place \"\(p.id)\" has no parent") }
            try ensure(parents.updateValue(parent, forKey: p.id) == nil, "the place \"\(p.id)\" is declared twice")
        }
        func known(_ id: String) -> Bool { id.isEmpty || parents[id] != nil }
        for (id, parent) in parents.sorted(by: { $0.key < $1.key }) {
            try ensure(known(parent), "the place \"\(id)\" lives under \"\(parent)\", which is not declared")
            var seen: Set<String> = [], at = id
            while !at.isEmpty {
                try ensure(seen.insert(at).inserted, "the place \"\(id)\" lives under itself")
                at = parents[at] ?? ""
            }
        }
        func names(_ t: PlaceTarget, _ what: @autoclosure () -> String) throws {
            if case .place(let id) = t { try ensure(known(id), "\(what()) names the place \"\(id)\", which is not declared") }
        }
        var routes: Set<String> = []
        for p in all {
            try ensure(!p.direct || p.screen != nil, "the place \"\(p.id)\" is direct and has no screen")
            if let route = p.screen {
                try ensure(!p.map, "the place \"\(p.id)\" is a map row and opens a screen")
                try ensure(routes.insert(route).inserted, "the screen \"\(route)\" is opened by two places")
            }
            for case .place(let id, _) in p.kids { try names(.place(id), "a row of \"\(p.id)\"") }
            try ensure(!p.map || topology != nil, "the place \"\(p.id)\" is a map row and there is no map")
            guard let doc = p.page else { continue }
            for v in (doc.primary.map { [$0] } ?? []) + doc.more {
                guard let verb = verbs.first(where: { $0.id == v }) else {
                    throw PlacesFault(description: "the page of \"\(p.id)\" offers the verb \"\(v)\", which is not declared")
                }
                try ensure(verb.uses.contains { $0.on == .place(p.id) }, "the page of \"\(p.id)\" offers the verb \"\(v)\", which does not apply there")
            }
            for block in doc.sections.flatMap(\.blocks) {
                switch block {
                case .ref(let r): try names(r.to, "a line of the page of \"\(p.id)\"")
                case .finding(let f): if let to = f.to { try names(to, "a finding of the page of \"\(p.id)\"") }
                case .mapDoor: try ensure(topology != nil, "the page of \"\(p.id)\" has a door to a map and there is no map")
                default: break
                }
            }
            try ensure(!doc.map || topology != nil, "the page of \"\(p.id)\" offers a map and there is none")
        }
        for l in lines { try ensure(!l.from.isEmpty && known(l.from), "a line comes from \"\(l.from)\", which is not declared") }
        var words: Set<String> = []
        for v in verbs {
            try ensure(!v.id.isEmpty && v.id == v.id.trimmingCharacters(in: .whitespacesAndNewlines), "a verb's word is empty or padded: \"\(v.id)\"")
            try ensure(words.insert(v.id).inserted, "the verb \"\(v.id)\" is declared twice")
            var on: Set<PlaceTarget> = []
            for u in v.uses {
                try names(u.on, "the verb \"\(v.id)\"")
                try ensure(on.insert(u.on).inserted, "the verb \"\(v.id)\" applies twice to one target")
            }
        }
        guard let t = topology else { return }
        var points: Set<PlaceTarget> = []
        for p in t.points {
            try names(p.at, "a point of the map")
            try ensure(t.lanes.indices.contains(p.lane), "a point of the map stands in lane \(p.lane) of \(t.lanes.count)")
            try ensure(points.insert(p.at).inserted, "the map shows one target twice")
        }
        try ensure((0..<max(t.lanes.count, 1)).contains(t.pivot), "the map's pivot lane \(t.pivot) is not one of its lanes")
        for e in t.edges { try ensure(points.contains(e.a) && points.contains(e.b), "a line of the map joins two points which are not both on it") }
        for f in t.findings { try ensure(points.contains(f.focus), "a finding of the map points at something which is not on it") }
    }
}
