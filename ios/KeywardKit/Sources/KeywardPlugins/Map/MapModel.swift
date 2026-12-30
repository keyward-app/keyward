import KeywardKit

/// Words on a map: the app's by key (the old client's keys, `map.samePassword`), a plugin's own, or a name as it is.
public indirect enum MapText: Hashable, Sendable {
    case app(String, [String: MapText] = [:])
    case plugin(String, PluginText)
    case raw(String)
    /// A count among another text's arguments.
    case number(Int)
    /// Several among another text's arguments, to be joined the language's way.
    case list([MapText])
}

/// A point's shape says its type; the state's mark sits inside it.
public enum MapShape: String, Sendable { case login, card, note, identity, ssh, host, cluster, coll, folder }

public struct MapMark: Hashable, Sendable {
    public let level: PlaceLevel
    public let text: MapText
}

public struct MapPoint: Hashable, Sendable, Identifiable {
    /// The node it steps to: `item:…`, `folder:…`, `collection:…`, `member:…`, `plugin:…` for a plugin's root and
    /// `<plugin>:…` for its places.
    public let id: String
    public var lane: Int
    /// `nil` for a person, who has `initials`.
    public var shape: MapShape?
    public var initials: String?
    public var isInvited = false
    public var level: PlaceLevel
    public var label: MapText
    public var mono = false
    /// The quiet second line, then its marks. A tight canvas drops the words and keeps the marks.
    public var sub: MapText
    public var marks: [MapMark] = []
    /// What the map is of.
    public var isAnchor = false
}

public struct MapEdge: Hashable, Sendable {
    public var a: String
    public var b: String
    public var kind: EdgeKind
    /// Critical or warning, where the line's colour repeats a mark.
    public var level: PlaceLevel?
    public var words: MapText
    /// Its words stand on the line always, not only under the pointer.
    public var chip = false
}

public struct MapFinding: Hashable, Sendable {
    public let level: PlaceLevel
    public let text: MapText
    public let focus: String
    public init(level: PlaceLevel, text: MapText, focus: String) { (self.level, self.text, self.focus) = (level, text, focus) }
}

public struct MapLegend: Hashable, Sendable {
    public let kind: EdgeKind
    public var level: PlaceLevel?
    public let text: MapText
}

/// A map, described: points in lanes and the lines between them.
public struct MapModel: Hashable, Sendable {
    public var points: [MapPoint]
    public var edges: [MapEdge]
    public var lanes: [MapText]
    /// The lane spread evenly; the others follow their neighbours.
    public var pivot: Int
    public var title: MapText
    public var place: MapText
    public var findings: [MapFinding] = []
    public var legend: [MapLegend] = []
}

/// A map that cannot be made of what was given: ids only.
public struct MapFault: Error, Hashable, Sendable, CustomStringConvertible {
    public let description: String
}
