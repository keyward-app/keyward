import KeywardKit

extension HealthLevel {
    public var place: PlaceLevel {
        switch self {
        case .critical: .critical
        case .action: .action
        case .warning: .warning
        case .healthy: .healthy
        case .unknown: .unknown
        }
    }
}

/// What of the vault the maps need: names, places and ids, no secrets.
public struct VaultParts: Sendable {
    public struct Entry: Sendable {
        public let id: String, kind: ItemKind, name: String, folder: String?, organization: String?, collections: [String]
        public init(id: String, kind: ItemKind, name: String, folder: String? = nil, organization: String? = nil, collections: [String] = []) {
            (self.id, self.kind, self.name, self.folder, self.organization, self.collections) = (id, kind, name, folder, organization, collections)
        }
    }
    public struct Named: Sendable {
        public let id: String, name: String, organization: String?
        public init(id: String, name: String, organization: String? = nil) { (self.id, self.name, self.organization) = (id, name, organization) }
    }
    public struct Person: Sendable {
        public let id: String, organization: String, email: String, role: OrganizationRole, isMe: Bool, access: [String: Access], isWaiting: Bool
        public init(id: String, organization: String, email: String, role: OrganizationRole, isMe: Bool, access: [String: Access], isWaiting: Bool = false) {
            (self.id, self.organization, self.email, self.role, self.isMe, self.access, self.isWaiting) = (id, organization, email, role, isMe, access, isWaiting)
        }
        public init(_ member: Member, in organization: String) {
            self.init(id: member.id, organization: organization, email: member.email, role: member.role, isMe: member.isMe, access: member.access, isWaiting: member.isWaiting)
        }
    }
    let items: [Entry], folders: [Named], collections: [Named], organizations: [Named]
    let reused: [String: [String]], levels: [String: (level: HealthLevel, reason: HealthReason)]

    public init(items: [Entry], folders: [Named], collections: [Named], organizations: [Named], reused: [String: [String]] = [:], levels: [String: (level: HealthLevel, reason: HealthReason)] = [:]) {
        (self.items, self.folders, self.collections, self.organizations, self.reused, self.levels) = (items, folders, collections, organizations, reused, levels)
    }

    public init(_ snapshot: Snapshot, _ health: VaultHealth?) {
        func named(_ v: Snapshot.Named) -> Named { Named(id: v.id, name: v.name, organization: v.organizationID) }
        let live = snapshot.items.filter { !$0.isTrashed }
        self.init(items: live.map { Entry(id: $0.id, kind: $0.kind, name: $0.name, folder: $0.folderID, organization: $0.organizationID, collections: $0.collectionIDs) },
                  folders: snapshot.folders.map(named), collections: snapshot.collections.map(named), organizations: snapshot.organizations.map(named),
                  reused: Dictionary(uniqueKeysWithValues: live.map { ($0.id, health?.reused(with: $0.id) ?? []) }),
                  levels: Dictionary(uniqueKeysWithValues: live.compactMap { item in health?[item.id]?.reasons.first.map { (item.id, ($0.level, $0)) } }))
    }
}

extension MapGraph {
    /// The ids are those of `MapPoint`: `item:…`, `folder:…` (without an id: no folder), `collection:…`, `organization:…`, `member:…`.
    public init(_ vault: VaultParts, members: [VaultParts.Person] = []) {
        let names = Dictionary(vault.organizations.map { ($0.id, $0.name) }) { first, _ in first }
        let folders = Set(vault.folders.map(\.id)), collections = Set(vault.collections.map(\.id))
        func home(_ item: VaultParts.Entry) -> String {
            if let c = item.collections.first(where: collections.contains) { return "collection:\(c)" }
            if let o = item.organization { return "organization:\(o)" }
            return "folder:\(item.folder.flatMap { folders.contains($0) ? $0 : nil } ?? "")"
        }
        func level(_ id: String) -> PlaceLevel { vault.levels[id]?.level.place ?? .unknown }
        let homes = Dictionary(grouping: vault.items, by: home)
        func inside(_ id: String) -> [String] {
            // An item of several collections stands in each of them.
            if id.hasPrefix("collection:") { return vault.items.filter { $0.collections.contains(String(id.dropFirst(11))) }.map { "item:\($0.id)" } }
            return (homes[id] ?? []).map { "item:\($0.id)" }
        }
        func box(_ id: String, _ name: MapText, _ kind: Box.Kind, _ organization: String?) -> Box {
            let items = inside(id)
            return Box(id: id, name: name, kind: kind, organization: organization.flatMap { names[$0] }.map { .raw($0) }, level: .worst(of: items.map { level(String($0.dropFirst(5))) }), items: items)
        }
        let boxes = [box("folder:", .app("noFolder"), .root, nil)] + vault.folders.map { box("folder:\($0.id)", .raw($0.name), .folder, nil) }
            + vault.collections.map { box("collection:\($0.id)", .raw($0.name), .collection, $0.organization) } + vault.organizations.map { box("organization:\($0.id)", .raw($0.name), .root, $0.id) }
        let named = Dictionary(boxes.map { ($0.id, $0.name) }) { first, _ in first }
        self.init(items: vault.items.map { item in
            let at = home(item), owner: MapText = item.organization.flatMap { names[$0] }.map { .raw($0) } ?? .app("personal")
            return Item(id: "item:\(item.id)", kind: item.kind, name: item.name, level: level(item.id), short: vault.levels[item.id]?.reason.mapWord, isShared: item.organization != nil,
                        home: at, path: [owner] + (at.hasPrefix("organization:") ? [] : [named[at] ?? .app("noFolder")]), partners: (vault.reused[item.id] ?? []).map { "item:\($0)" })
        }, boxes: boxes, organizations: vault.organizations.map { o in
            Organization(id: "organization:\(o.id)", name: .raw(o.name), collections: vault.collections.filter { $0.organization == o.id }.map { "collection:\($0.id)" })
        }, members: members.map { m in
            Member(id: "member:\(m.id)", organization: "organization:\(m.organization)", name: nil, email: m.email, role: m.role.rawValue, isYou: m.isMe, status: m.isWaiting ? .accepted : .confirmed,
                   // No server tells it, so the map does not either.
                   twoFactor: nil, level: .healthy, accessAll: m.role != .member,
                   access: Dictionary(uniqueKeysWithValues: m.access.map { ("collection:\($0.key)", $0.value == .write ? .edit : .read) }))
        })
    }
}

private extension HealthReason {
    var mapWord: MapText? {
        switch self {
        case .reused: .app("health.reused")
        case .duplicate: .app("health.duplicate")
        case .expired: .app("health.expired")
        case .expiresSoon: .app("health.expiring")
        case .oldPassword: .app("health.old")
        default: nil
        }
    }
}
