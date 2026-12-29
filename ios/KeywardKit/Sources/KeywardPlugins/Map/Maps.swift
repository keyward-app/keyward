import KeywardKit

extension MapModel {
    /// An item's relations: where it lives, what shares its password or its service, what of the plugins takes it, and
    /// where those live.
    public static func relations(of id: String, in graph: MapGraph) throws -> MapModel {
        guard let item = graph.item(id) else { throw MapFault(description: "relations of \"\(id)\", which is not an item") }
        guard let home = graph.box(item.home) else { throw MapFault(description: "the item \"\(id)\" lives in \"\(item.home)\", which is not there") }
        var points: [MapPoint] = [], edges: [MapEdge] = [], known: Set<String> = []
        func add(_ p: MapPoint) { if known.insert(p.id).inserted { points.append(p) } }
        func livesIn(_ item: MapGraph.Item) -> MapText { .app(item.isShared ? "map.inCollection" : "map.inFolder") }

        add(graph.point(home, lane: 0))
        var anchor = graph.point(item, lane: 1)
        anchor.isAnchor = true
        add(anchor)
        edges.append(MapEdge(a: home.id, b: id, kind: .in, words: livesIn(item)))
        let partners = item.partners.compactMap(graph.item)
        for p in partners {
            add(graph.point(p, lane: 2))
            edges.append(MapEdge(a: id, b: p.id, kind: .svc, level: .critical, words: .app("map.samePassword"), chip: true))
        }
        if let service = service(of: item.name) {
            let shown = Set(item.partners + [id])
            for s in graph.items where !shown.contains(s.id) && Self.service(of: s.name) == service {
                add(graph.point(s, lane: 2))
                edges.append(MapEdge(a: id, b: s.id, kind: .svc, words: .app("map.sameService")))
            }
        }
        let taking = graph.lines.filter { $0.to == id && graph.has($0.from) }
        for l in taking {
            add(try graph.point(l.from, lane: 2))
            edges.append(MapEdge(a: id, b: l.from, kind: l.kind, level: l.level, words: l.words, chip: l.level == .critical))
        }
        // Where the ones it is tied to live, when that is somewhere else.
        for p in points where p.lane == 2 {
            if let tied = graph.item(p.id) {
                guard tied.home != home.id, let box = graph.box(tied.home), box.kind != .root else { continue }
                add(graph.point(box, lane: 3))
                edges.append(MapEdge(a: p.id, b: box.id, kind: .in, words: livesIn(tied)))
            } else {
                for l in graph.lines where l.from == p.id && graph.has(l.to) && graph.item(l.to) == nil {
                    add(try graph.point(l.to, lane: 3))
                    edges.append(MapEdge(a: p.id, b: l.to, kind: l.kind, words: l.words))
                }
            }
        }

        var findings = partners.map { MapFinding(level: .critical, text: .app("map.findSamePassword", ["name": .raw($0.name)]), focus: $0.id) }
        for l in taking { if let text = l.finding { findings.append(MapFinding(level: try graph.point(l.from, lane: 2).level, text: text, focus: l.from)) } }
        for at in points.indices where points[at].shape == .coll {
            let p = points[at]
            // Who sees it, in words: the access map's business, a line here.
            let seers = graph.members.filter { $0.status != .invited && $0.reach(p.id) != nil }
            let without = seers.count { $0.twoFactor == false }
            points[at].sub = .app("map.seenBy", ["org": graph.box(p.id)?.organization ?? .raw(""), "n": .number(seers.count)])
            guard without > 0 else { continue }
            points[at].marks = [MapMark(level: .warning, text: .app("map.withoutTwoFactor", ["n": .number(without)]))]
            points[at].level = .warning
            if p.lane > 1 {
                findings.append(MapFinding(level: .warning, text: .app("map.findSeenWithout", ["coll": p.label, "n": .number(seers.count), "k": .number(without)]), focus: p.id))
            }
        }
        if !item.isShared { findings.append(MapFinding(level: .healthy, text: .app("map.findOnlyYou"), focus: home.id)) }

        let used = Set(points.map(\.lane)).sorted()
        for at in points.indices { points[at].lane = used.firstIndex(of: points[at].lane)! }
        let captions = ["map.laneWhere", "map.laneItem", "map.laneTied", "map.laneTheirs"]
        let path = item.path.dropFirst().reduce(item.path.first ?? .app("root")) { .app("map.placeJoin", ["a": $0, "b": $1]) }
        return MapModel(points: points, edges: edges, lanes: used.map { .app(captions[$0]) }, pivot: used.firstIndex(of: 2) ?? 1,
                        title: .app("map.relationsOf", ["name": .raw(item.name)]),
                        place: .app("map.relationsPlace", ["place": path, "kind": item.kind.mapName, "n": .number(points.count - 1)]),
                        findings: findings,
                        legend: [MapLegend(kind: .svc, level: .critical, text: .app("map.samePassword")), MapLegend(kind: .svc, text: .app("map.sameService")),
                                 MapLegend(kind: .in, text: .app("map.livesIn")), MapLegend(kind: .token, text: .app("map.token")),
                                 MapLegend(kind: .route, text: .app("map.keyAccepted")), MapLegend(kind: .refused, level: .critical, text: .app("map.refused"))])
    }

    /// The part of a name before " — ": "AWS — production" and "AWS — billing" are one service.
    static func service(of name: String) -> String? {
        name.prefixMatch(of: /(.+?)\s+[—–\-]\s+/).map { $0.1.trimmingCharacters(in: .whitespaces).lowercased() }
    }

    /// Who reaches what in an organization. Its findings are worked out elsewhere and given.
    public static func access(to id: String, in graph: MapGraph, findings: [MapFinding] = []) throws -> MapModel {
        guard let organization = graph.organization(id) else { throw MapFault(description: "access to \"\(id)\", which is not an organization") }
        let members = graph.members.filter { $0.organization == id }, collections = organization.collections.compactMap(graph.box)
        var points = members.map { graph.point($0, lane: 0) }, edges: [MapEdge] = []
        for c in collections {
            var p = graph.point(c, lane: 1)
            p.sub = .app("map.collectionSub", ["items": .app("count.items", ["n": .number(c.items.count)]), "n": .number(members.count { $0.reach(c.id) != nil })])
            points.append(p)
        }
        var placed = Set(points.map(\.id)), items = 0
        for c in collections {
            for item in c.items.compactMap(graph.item) where placed.insert(item.id).inserted {
                points.append(graph.point(item, lane: 2))
                items += 1
                edges.append(MapEdge(a: c.id, b: item.id, kind: .in, words: .app("map.inCollection")))
            }
        }
        let critical = Set(collections.filter { $0.items.contains { graph.item($0)?.level == .critical } }.map(\.id))
        for m in members {
            for c in collections {
                guard let reach = m.reach(c.id) else { continue }
                let name = MapText.app("perm.\(reach.rawValue)"), permission = m.accessAll ? .app("map.permAll", ["perm": name]) : name
                var edge = MapEdge(a: m.id, b: c.id, kind: reach.edge, words: permission)
                if m.status == .invited {
                    (edge.kind, edge.words) = (.invite, .app("map.invitedPerm", ["perm": permission]))
                } else if m.twoFactor == false, critical.contains(c.id) {
                    (edge.level, edge.chip, edge.words) = (.critical, true, .app("map.readsWithout", ["coll": c.name]))
                } else if m.twoFactor == false {
                    (edge.level, edge.words) = (.warning, .app("map.noTwoFactorPerm", ["perm": permission]))
                }
                edges.append(edge)
            }
        }
        func count(_ what: String, _ n: Int) -> MapText { .app("count.\(what)", ["n": .number(n)]) }
        return MapModel(points: points, edges: edges, lanes: ["map.laneMembers", "map.laneCollections", "map.laneItems"].map { .app($0) }, pivot: 0,
                        title: .app("map.accessOf", ["name": organization.name]),
                        place: .app("map.accessPlace", ["members": count("members", members.count), "colls": count("collections", organization.collections.count), "items": count("items", items)]),
                        findings: findings,
                        legend: [MapLegend(kind: .manage, text: .app("perm.manage")), MapLegend(kind: .edit, text: .app("perm.edit")), MapLegend(kind: .read, text: .app("perm.read")),
                                 MapLegend(kind: .hidden, text: .app("perm.readHidden")), MapLegend(kind: .invite, text: .app("map.invite"))])
    }

    /// The map a plugin declares; its places must be in the graph. `nil` when it declares none.
    public static func topology(of plugin: String, _ places: PluginPlaces, in graph: MapGraph) throws -> MapModel? {
        guard let t = places.topology else { return nil }
        func say(_ text: PluginText) -> MapText { .plugin(plugin, text) }
        return MapModel(points: try t.points.map { try graph.point($0.at.mapID(plugin), lane: $0.lane) },
                        edges: t.edges.map { MapEdge(a: $0.a.mapID(plugin), b: $0.b.mapID(plugin), kind: $0.kind, level: $0.level, words: say($0.words), chip: $0.chip) },
                        lanes: t.lanes.map(say), pivot: t.pivot, title: say(t.title), place: say(t.place),
                        findings: t.findings.map { MapFinding(level: $0.level, text: say($0.text), focus: $0.focus.mapID(plugin)) },
                        legend: t.legend.map { MapLegend(kind: $0.kind, level: $0.level, text: say($0.text)) })
    }
}

extension MapGraph.Permission {
    fileprivate var edge: EdgeKind {
        switch self {
        case .manage: .manage
        case .edit, .editHidden: .edit
        case .read: .read
        case .readHidden: .hidden
        }
    }
}
