import KeywardKit

/// What the maps are made of, by value: the vault's items and where they live, who sees them, and the places plugins
/// declare. Ids are those of `MapPoint`. The app fills it from its own model.
public struct MapGraph: Sendable {
    public struct Item: Sendable {
        public let id: String, kind: ItemKind, name: String
        public var level: PlaceLevel
        /// Its state in a word; said on the map when the level is loud.
        public var short: MapText?
        public let isShared: Bool
        /// The box it lives in, and the names on the way there.
        public let home: String, path: [MapText]
        /// Other items with its password.
        public let partners: [String]
        public init(id: String, kind: ItemKind, name: String, level: PlaceLevel, short: MapText?, isShared: Bool, home: String, path: [MapText], partners: [String]) {
            (self.id, self.kind, self.name, self.level, self.short) = (id, kind, name, level, short)
            (self.isShared, self.home, self.path, self.partners) = (isShared, home, path, partners)
        }
    }
    /// What an item lives in.
    public struct Box: Sendable {
        /// `root`: the personal vault or an organization itself, for an item in no folder or collection.
        public enum Kind: String, Sendable { case folder, collection, root }
        public let id: String, name: MapText, kind: Kind
        public let organization: MapText?
        public let level: PlaceLevel
        /// In the order they are listed.
        public let items: [String]
        public init(id: String, name: MapText, kind: Kind, organization: MapText?, level: PlaceLevel, items: [String]) {
            (self.id, self.name, self.kind, self.organization, self.level, self.items) = (id, name, kind, organization, level, items)
        }
    }
    public enum Permission: String, Sendable { case manage, edit, editHidden, read, readHidden }
    public enum MemberStatus: String, Sendable { case invited, accepted, confirmed, revoked }
    public struct Member: Sendable {
        public let id: String, organization: String, name: String?, email: String
        /// `owner`, `admin`, `user`…: the end of the key `role.owner`.
        public let role: String
        public let isYou: Bool, status: MemberStatus
        /// `nil`: not known.
        public let twoFactor: Bool?
        public let level: PlaceLevel
        public let accessAll: Bool
        /// By the collection's id.
        public let access: [String: Permission]
        public init(id: String, organization: String, name: String?, email: String, role: String, isYou: Bool, status: MemberStatus,
                    twoFactor: Bool?, level: PlaceLevel, accessAll: Bool, access: [String: Permission]) {
            (self.id, self.organization, self.name, self.email, self.role, self.isYou) = (id, organization, name, email, role, isYou)
            (self.status, self.twoFactor, self.level, self.accessAll, self.access) = (status, twoFactor, level, accessAll, access)
        }
        func reach(_ collection: String) -> Permission? { accessAll ? .manage : access[collection] }
    }
    public struct Organization: Sendable {
        public let id: String, name: MapText, collections: [String]
        public init(id: String, name: MapText, collections: [String]) { (self.id, self.name, self.collections) = (id, name, collections) }
    }
    struct Place: Sendable {
        let id: String, title: MapText, sub: MapText?, level: PlaceLevel, word: MapText?, isCluster: Bool, mono: Bool
    }
    struct Line: Sendable {
        let from: String, to: String, kind: EdgeKind, level: PlaceLevel?, words: MapText, finding: MapText?
    }

    /// In the vault's order, without the trash.
    private(set) var items: [Item]
    let members: [Member]
    private(set) var lines: [Line] = []
    private var itemAt: [String: Int]
    private let boxes: [String: Box]
    private let organizations: [String: Organization]
    private var places: [String: Place] = [:]

    public init(items: [Item], boxes: [Box], organizations: [Organization] = [], members: [Member] = []) {
        (self.items, self.members) = (items, members)
        itemAt = Dictionary(items.enumerated().map { ($1.id, $0) }) { first, _ in first }
        self.boxes = Dictionary(boxes.map { ($0.id, $0) }) { first, _ in first }
        self.organizations = Dictionary(organizations.map { ($0.id, $0) }) { first, _ in first }
    }

    /// Adds a plugin's places and lines. What it found about an item is said of the item where it is more serious than
    /// what the item says itself.
    public mutating func add(_ plugin: String, _ declared: PluginPlaces) {
        for p in declared.all {
            add(Place(id: PlaceTarget.place(p.id).mapID(plugin), title: .plugin(plugin, p.rowTitle ?? p.title), sub: p.subtitle.map { .plugin(plugin, $0) },
                      level: p.level, word: (p.short ?? p.why).map { .plugin(plugin, $0) }, isCluster: p.find?.group == .clusters, mono: p.mono))
        }
        for l in declared.lines {
            add(Line(from: PlaceTarget.place(l.from).mapID(plugin), to: PlaceTarget.item(l.item).mapID(plugin), kind: l.kind, level: l.level,
                     words: .plugin(plugin, l.words), finding: nil))
        }
        for m in declared.marks {
            guard let at = itemAt[PlaceTarget.item(m.item).mapID(plugin)], m.level < items[at].level else { continue }
            (items[at].level, items[at].short) = (m.level, .plugin(plugin, m.short))
        }
    }
    mutating func add(_ place: Place) { places[place.id] = place }
    mutating func add(_ line: Line) { lines.append(line) }

    func item(_ id: String) -> Item? { itemAt[id].map { items[$0] } }
    func box(_ id: String) -> Box? { boxes[id] }
    func organization(_ id: String) -> Organization? { organizations[id] }
    func has(_ id: String) -> Bool { itemAt[id] != nil || boxes[id] != nil || places[id] != nil }

    // MARK: Points

    func point(_ id: String, lane: Int) throws -> MapPoint {
        if let item = item(id) { return point(item, lane: lane) }
        if let box = box(id) { return point(box, lane: lane) }
        // The daemon may still speak of what this vault has no more: one such point does not take the map away.
        if id.hasPrefix("item:") { return MapPoint(id: id, lane: lane, shape: .login, level: .unknown, label: .app("This item is gone"), sub: .raw("")) }
        guard let p = places[id] else { throw MapFault(description: "the map has no \"\(id)\"") }
        return MapPoint(id: id, lane: lane, shape: p.isCluster ? .cluster : .host, level: p.level, label: p.title, mono: p.mono, sub: p.sub ?? .raw(""),
                        marks: p.level.isLoud || p.level == .unknown ? [MapMark(level: p.level, text: p.word ?? .app("level.\(p.level.rawValue)"))] : [])
    }

    func point(_ item: Item, lane: Int) -> MapPoint {
        MapPoint(id: item.id, lane: lane, shape: item.kind.shape, level: item.level, label: .raw(item.name), sub: item.kind.mapName,
                 marks: item.level.isLoud ? [MapMark(level: item.level, text: item.short ?? .app("level.\(item.level.rawValue)"))] : [])
    }

    func point(_ box: Box, lane: Int) -> MapPoint {
        MapPoint(id: box.id, lane: lane, shape: box.kind == .collection ? .coll : .folder, level: box.level.isLoud ? box.level : .healthy, label: box.name,
                 sub: box.kind == .collection ? .app("map.collectionOf", ["org": box.organization ?? .app("personal")]) : .app("map.folderOf", ["owner": .app("personal")]))
    }

    func point(_ m: Member, lane: Int) -> MapPoint {
        var marks: [MapMark] = []
        if m.twoFactor == false { marks.append(MapMark(level: .warning, text: .app("map.noTwoFactor"))) }
        if m.status == .accepted { marks.append(MapMark(level: .action, text: .app("map.pending"))) }
        if m.status == .invited { marks.append(MapMark(level: .unknown, text: .app("status.invited"))) }
        let name = m.name ?? m.email
        return MapPoint(id: m.id, lane: lane, initials: String(name.split(whereSeparator: \.isWhitespace).compactMap(\.first).prefix(2)).uppercased(),
                        isInvited: m.status == .invited, level: m.level, label: m.isYou ? .app("map.you", ["name": .raw(name)]) : .raw(name),
                        sub: .app("role.\(m.role)"), marks: marks)
    }
}

extension ItemKind {
    var shape: MapShape {
        switch self {
        case .login: .login
        case .note: .note
        case .card: .card
        case .identity: .identity
        case .sshKey: .ssh
        }
    }
    var mapName: MapText {
        switch self {
        case .login: .app("kind.login")
        case .note: .app("kind.secure_note")
        case .card: .app("kind.card")
        case .identity: .app("kind.identity")
        case .sshKey: .app("kind.ssh_key")
        }
    }
}

extension PlaceTarget {
    /// The id of its point among everything a map may show.
    public func mapID(_ plugin: String) -> String {
        switch self {
        case .place(""): "plugin:\(plugin)"
        case .place(let id): "\(plugin):\(id)"
        case .item(let id): "item:\(id)"
        }
    }
}
