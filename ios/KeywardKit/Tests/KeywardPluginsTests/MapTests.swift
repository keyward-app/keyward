import CoreGraphics
import Foundation
import KeywardKit
import Testing
@testable import KeywardPlugins

/// What the old client's code made of the same input: `Tools/map_golden.ts`.
private struct Golden: Decodable {
    struct Layout: Decodable {
        struct Lanes: Decodable { let x: [Double], gap: Double, width: Double }
        struct Placed: Decodable { let left: Double, width: Double?, portL: Double?, portR: Double? }
        struct Fit: Decodable { let cap: Double, compact: Bool, tries: Int, paint: Double }
        struct Port: Decodable { let id: String, x: Double, y: Double }
        struct Line: Decodable { let L: String, R: String, curve: [Double], mid: [Double] }
        struct Through: Decodable { let nodes: [String], edges: [Int] }
        let width: Double, height: Double, nodeW: [String: Double], capW: [Double], over: Double, lane: Lanes, laneW: [Double], ports: [Port], fits: [Fit]
        let ys: [String: Double], placed: [String: Placed], capX: [Double], lines: [Line], through: [String: Through], chips: [String: [Int]]
    }
    struct Model: Decodable { let graph: String, kind: String, anchor: String, model: JSON, layout: Layout }
    struct Random: Decodable {
        struct Node: Decodable { let id: String, lane: Int }
        struct Edge: Decodable { let a: String, b: String, chip: Bool }
        let lanes: Int, pivot: Int, nodes: [Node], edges: [Edge], layout: Layout
    }
    let tokens: [String: Double], graphs: [String: JSON], models: [Model], random: [Random]

    static let shared = Result {
        try JSONDecoder().decode(Golden.self, from: Data(contentsOf: try #require(Bundle.module.url(forResource: "map", withExtension: "json", subdirectory: "Fixtures"))))
    }
}

// The old client's form of a text and a model, read and written.
extension MapText {
    fileprivate init(old j: JSON) throws {
        func args(_ j: JSON) throws -> [String: MapText] {
            guard case .object(let o) = j else { return [:] }
            return try o.mapValues { if case .int(let n) = $0 { .number(Int(n)) } else if let s = $0.text { .raw(s) } else if !$0["list"].isNull { .list(try $0["list"].array.map { try $0.text.map(MapText.raw) ?? MapText(old: $0) }) } else { try MapText(old: $0) } }
        }
        if let raw = j["raw"].text { self = .raw(raw) } else if let key = j["key"].text { self = .app(key, try args(j["args"])) } else {
            let ext = try #require(j["ext"].text), dot = try #require(ext.firstIndex(of: "."))
            self = .plugin(String(ext[..<dot]), .key(String(ext[ext.index(after: dot)...]), args: j["args"]))
        }
    }
    /// The old client tells no word from a text without a key when it is an argument.
    fileprivate func old(argument: Bool = false) -> JSON {
        switch self {
        case .raw(let s): argument ? .string(s) : ["raw": .string(s)]
        case .number(let n): .int(Int64(n))
        case .list(let l): ["list": .array(l.map { $0.old(argument: true) })]
        case .app(let key, let args): args.isEmpty ? ["key": .string(key)] : ["key": .string(key), "args": .object(args.mapValues { $0.old(argument: true) })]
        case .plugin(let p, let text): Self.old(p, text)
        }
    }
    private static func old(_ plugin: String, _ text: PluginText) -> JSON {
        switch text {
        case .raw(let s): ["raw": .string(s)]
        case .key(let k, let args):
            if case .object(let o) = args {
                ["ext": .string("\(plugin).\(k)"), "args": .object(o.mapValues { v in PluginText(argument: v).map { old(plugin, $0) } ?? v })]
            } else { ["ext": .string("\(plugin).\(k)")] }
        }
    }
}

/// Without what is `false`, and with a word among arguments written one way.
private func plain(_ j: JSON) -> JSON {
    switch j {
    case .array(let a): return .array(a.map(plain))
    case .object(let o):
        if o.count == 1, let raw = o["raw"] { return raw }
        return .object(o.filter { $0.value != .bool(false) }.mapValues(plain))
    default: return j
    }
}

extension MapModel {
    fileprivate var old: JSON {
        func object(_ pairs: [(String, JSON?)]) -> JSON { .object(Dictionary(uniqueKeysWithValues: pairs.compactMap { k, v in v.map { (k, $0) } })) }
        return [
            "nodes": .array(points.map { p in object([
                ("id", .string(p.id)), ("lane", .int(Int64(p.lane))), ("nav", .string(p.id)), ("shape", p.shape.map { .string($0.rawValue) }), ("avatar", p.initials.map(JSON.string)),
                ("invited", .bool(p.isInvited)), ("level", .string(p.level.rawValue)), ("label", p.label.old()), ("mono", .bool(p.mono)), ("sub", p.sub.old()),
                ("marks", .array(p.marks.map { ["level": .string($0.level.rawValue), "text": $0.text.old()] })), ("anchor", .bool(p.isAnchor)),
            ]) }),
            "edges": .array(edges.map { object([("a", .string($0.a)), ("b", .string($0.b)), ("kind", .string($0.kind.rawValue)), ("level", $0.level.map { .string($0.rawValue) }),
                                                ("words", $0.words.old()), ("chip", .bool($0.chip))]) }),
            "lanes": .array(lanes.map { $0.old() }), "pivot": .int(Int64(pivot)), "title": title.old(), "place": place.old(),
            "findings": .array(findings.map { ["level": .string($0.level.rawValue), "text": $0.text.old(), "focus": .string($0.focus)] }),
            "legend": .array(legend.map { object([("kind", .string($0.kind.rawValue)), ("level", $0.level.map { .string($0.rawValue) }), ("text", $0.text.old())]) }),
        ]
    }
}

extension MapGraph {
    fileprivate init(old g: JSON, plugins: Bool = true) throws {
        let kinds: [String: ItemKind] = ["login": .login, "secure_note": .note, "card": .card, "identity": .identity, "ssh_key": .sshKey]
        func text(_ j: JSON) throws -> MapText? { j.isNull ? nil : try MapText(old: j) }
        func level(_ j: JSON) -> PlaceLevel { PlaceLevel(rawValue: j["level"].text ?? "") }
        func string(_ j: JSON) throws -> String { try #require(j.text) }
        self.init(
            items: try g["items"].array.map { i in
                Item(id: try string(i["id"]), kind: try #require(try kinds[string(i["kind"])]), name: try string(i["name"]), level: level(i), short: try text(i["short"]),
                     isShared: i["shared"] == true, home: try string(i["home"]), path: try i["path"].array.map(MapText.init(old:)), partners: i["partners"].array.compactMap(\.text))
            },
            boxes: try g["boxes"].array.map { b in
                Box(id: try string(b["id"]), name: try MapText(old: b["name"]), kind: try #require(try MapGraph.Box.Kind(rawValue: string(b["kind"]))), organization: try text(b["org"]), level: level(b), items: b["items"].array.compactMap(\.text))
            },
            organizations: try g["orgs"].array.map { Organization(id: try string($0["id"]), name: try MapText(old: $0["name"]), collections: $0["collections"].array.compactMap(\.text)) },
            members: try g["members"].array.map { m in
                var access: [String: Permission] = [:]
                if case .object(let o) = m["access"] { access = o.compactMapValues { $0.text.flatMap(Permission.init) } }
                return Member(id: try string(m["id"]), organization: try string(m["org"]), name: m["name"].text, email: try string(m["email"]), role: try string(m["role"]), isYou: m["isYou"] == true,
                              status: try #require(try MemberStatus(rawValue: string(m["status"]))), twoFactor: m["twoFactor"].isNull ? nil : m["twoFactor"] == true, level: level(m), accessAll: m["all"] == true, access: access)
            })
        guard plugins else { return }
        for p in g["places"].array {
            add(Place(id: try string(p["id"]), title: try MapText(old: p["title"]), sub: try text(p["sub"]), level: level(p), word: try text(p["word"]), isCluster: p["cluster"] == true, mono: p["mono"] == true))
        }
        for l in g["lines"].array {
            add(Line(from: try string(l["from"]), to: try string(l["to"]), kind: EdgeKind(rawValue: try string(l["kind"])), level: l["level"].text.map(PlaceLevel.init(rawValue:)), words: try MapText(old: l["words"]), finding: try text(l["finding"])))
        }
    }
}

private func point(_ id: String, _ lane: Int) -> MapPoint { MapPoint(id: id, lane: lane, level: .healthy, label: .raw(id), sub: .raw("")) }
private func map(_ points: [MapPoint], _ edges: [MapEdge], lanes: Int, pivot: Int) -> MapModel {
    MapModel(points: points, edges: edges, lanes: (0..<lanes).map { .raw("lane \($0)") }, pivot: pivot, title: .raw(""), place: .raw(""))
}
private func edge(_ a: String, _ b: String, chip: Bool = false) -> MapEdge { MapEdge(a: a, b: b, kind: .in, words: .raw(""), chip: chip) }

@Suite struct MapTests {
    private let t = { var t = MapLayout.Tokens(); t.padX = 40; return t }()

    // MARK: Against the old client

    @Test func theModelsAreTheOldClients() throws {
        let golden = try Golden.shared.get()
        var seen: [String: Int] = [:]
        for m in golden.models {
            let graph = try MapGraph(old: #require(golden.graphs[m.graph]))
            let made: MapModel
            switch m.kind {
            case "relations": made = try .relations(of: m.anchor, in: graph)
            case "access":
                made = try .access(to: m.anchor, in: graph, findings: m.model["findings"].array.map { MapFinding(level: .init(rawValue: $0["level"].text ?? ""), text: try MapText(old: $0["text"]), focus: $0["focus"].text ?? "") })
            // The demo draws its topology by hand and declares none.
            default: guard m.graph == "ssh" else { continue }
                made = try #require(try .topology(of: "ssh", Stand("ssh").json["places"].read(), in: graph))
            }
            #expect(plain(made.old) == plain(m.model), "\(m.graph) \(m.kind) \(m.anchor)")
            seen[m.kind, default: 0] += 1
        }
        #expect(seen == ["relations": 14, "access": 2, "topology": 1])
    }

    @Test func aPluginsPlacesAndMarksComeIntoTheGraph() throws {
        let golden = try Golden.shared.get(), old = try #require(golden.graphs["ssh"]), places: PluginPlaces = try Stand("ssh").json["places"].read()
        // The vault as it is without the plugin: the key says nothing of itself.
        guard case .object(var vault) = old else { Issue.record("no graph"); return }
        vault["items"] = .array(old["items"].array.map { item in
            guard item["id"] == "item:key-prod" else { return item }
            var item = item
            (item["level"], item["short"]) = ("unknown", .null)
            return item
        })
        var graph = try MapGraph(old: .object(vault), plugins: false)
        #expect(try MapModel.relations(of: "item:key-prod", in: graph).points.count == 3, "its folder, itself, the other key of its name")
        graph.add("ssh", places)
        for m in golden.models where m.graph == "ssh" {
            let made = m.kind == "topology" ? try MapModel.topology(of: "ssh", places, in: graph) : try .relations(of: m.anchor, in: graph)
            #expect(made.map { plain($0.old) } == plain(m.model), "\(m.anchor)")
        }
    }

    @Test func aKeyThatIsGoneFromTheVaultLeavesTheMapStanding() throws {
        let golden = try Golden.shared.get(), places: PluginPlaces = try Stand("ssh").json["places"].read()
        guard case .object(var vault) = try #require(golden.graphs["ssh"]) else { Issue.record("no graph"); return }
        vault["items"] = .array(vault["items"]?.array.filter { $0["id"] != "item:key-prod" } ?? [])
        let made = try #require(try MapModel.topology(of: "ssh", places, in: MapGraph(old: .object(vault))))
        #expect(made.points.count == 3)
        #expect(made.points.first { $0.id == "item:key-prod" }?.level == .unknown)
    }

    @Test func theCoordinatesAreTheOldClients() throws {
        let golden = try Golden.shared.get()
        var t = MapLayout.Tokens()
        #expect(golden.tokens == ["top": t.top, "bottom": t.bottom, "gap": t.gap, "maxStep": t.maxStep, "minLaneGap": t.minLaneGap, "maxLaneGap": t.maxLaneGap,
                                  "minWidth": t.minWidth, "padX": t.padX, "cap": t.cap, "u": t.unit])
        t = .init()
        var cases = golden.random.map { r in (map(r.nodes.map { point($0.id, $0.lane) }, r.edges.map { edge($0.a, $0.b, chip: $0.chip) }, lanes: r.lanes, pivot: r.pivot), r.layout) }
        cases += golden.models.map { m in
            (map(m.model["nodes"].array.map { point($0["id"].text!, Int($0["lane"].int!)) }, m.model["edges"].array.map { edge($0["a"].text!, $0["b"].text!, chip: $0["chip"] == true) },
                 lanes: m.model["lanes"].array.count, pivot: Int(m.model["pivot"].int!)), m.layout)
        }
        #expect(cases.count == 58)
        for (n, (map, old)) in cases.enumerated() {
            let y = MapLayout.vertical(map, height: old.height, t)
            #expect(y == old.ys, "case \(n)")
            let widths = try MapLayout.laneWidths(map, points: old.nodeW, captions: old.capW)
            #expect(widths == old.laneW)
            let over = MapLayout.overflow(widths, room: max(t.minWidth, old.width) - t.padX * 2)
            #expect(over == old.over)
            var fits = [MapLayout.Fit(t)]
            while let next = fits.last!.next(overflow: over, lanes: map.lanes.count) { fits.append(next) }
            #expect(fits == old.fits.map { .init(cap: $0.cap, isCompact: $0.compact, tries: $0.tries) } && fits.map { $0.paintCap() } == old.fits.map(\.paint))
            let lanes = MapLayout.horizontal(widths, width: old.width, t)
            #expect(lanes == .init(x: old.lane.x, gap: old.lane.gap, width: old.lane.width), "case \(n)")
            func role(_ l: Int) -> MapLayout.Role { MapLayout.role(of: l, lanes: map.lanes.count) }
            let placed = Dictionary(uniqueKeysWithValues: map.points.map { ($0.id, MapLayout.place(role($0.lane), laneX: lanes.x[$0.lane], laneWidth: widths[$0.lane], width: old.nodeW[$0.id]!)) })
            #expect(placed == old.placed.mapValues { .init(left: $0.left, width: $0.width, portLeft: $0.portL, portRight: $0.portR) })
            #expect(map.lanes.indices.map { MapLayout.captionX(role($0), laneX: lanes.x[$0], laneWidth: widths[$0], width: old.capW[$0], canvas: lanes.width) } == old.capX)
            let edges = try MapLayout.orient(map), drawn = try MapLayout.draw(edges, placed: placed, y: y)
            #expect(edges.map { [$0.left, $0.right] } == old.lines.map { [$0.L, $0.R] })
            #expect(drawn.curves.map { [$0.from, $0.control1, $0.control2, $0.to].flatMap { [Double($0.x), Double($0.y)] } } == old.lines.map(\.curve), "case \(n)")
            #expect(drawn.curves.map { [Double($0.middle.x), Double($0.middle.y)] } == old.lines.map(\.mid))
            #expect(drawn.ports == old.ports.map { .init(point: $0.id, at: CGPoint(x: $0.x, y: $0.y)) })
            for p in map.points {
                let through = MapLayout.paths(through: p.id, edges)
                #expect(through == .init(points: Set(old.through[p.id]!.nodes), edges: Set(old.through[p.id]!.edges)))
                #expect(MapLayout.chips(edges, focus: through, hover: p.id) == old.chips[p.id])
            }
            #expect(MapLayout.chips(edges, focus: nil, hover: nil) == old.chips["none"])
        }
    }

    // MARK: layout.test.ts

    @Test func thePivotLaneIsSpreadEvenlyAndCentred() {
        let y = MapLayout.vertical(map([point("a", 0), point("b", 0), point("c", 0)], [], lanes: 1, pivot: 0), height: 900, t)
        #expect(y["b"]! - y["a"]! == 136 && y["c"]! - y["b"]! == 136 && (y["a"]! + y["c"]!) / 2 == (72 + 900 - 32) / 2)
    }

    @Test func aLaneFollowsTheMeanOfItsPlacedNeighbours() {
        let y = MapLayout.vertical(map([point("a", 0), point("b", 0), point("x", 1)], [edge("a", "x"), edge("b", "x")], lanes: 2, pivot: 0), height: 900, t)
        #expect(y["x"] == (((y["a"]! + y["b"]!) / 2) / 4).rounded() * 4)
    }

    @Test func pointsOfALaneStayAGapApartAndInsideTheCanvas() {
        let ys = MapLayout.spread([100, 100, 100, 100], gap: 56, top: 72, bottom: 400).sorted()
        #expect(zip(ys, ys.dropFirst()).allSatisfy { $1 - $0 >= 56 } && ys[0] >= 72 && ys.allSatisfy { $0.truncatingRemainder(dividingBy: 4) == 0 })
        #expect(MapLayout.spread([], gap: 56, top: 72, bottom: 400).isEmpty)
    }

    @Test func fittingGoesCompactFirstThenShrinksTheCapFourTimes() throws {
        var f = try #require(MapLayout.Fit(t).next(overflow: 100, lanes: 4))
        #expect(f == .init(cap: 288, isCompact: true, tries: 0))
        f = try #require(f.next(overflow: 100, lanes: 4))
        #expect(f.cap == 288 - 25 - 8)
        for _ in 0..<3 { f = try #require(f.next(overflow: 100, lanes: 4)) }
        #expect(f.tries == 4 && f.next(overflow: 100, lanes: 4) == nil && MapLayout.Fit(t).next(overflow: 0, lanes: 4) == nil)
        #expect(MapLayout.Fit(cap: 10, isCompact: true, tries: 4).paintCap() == 144)
    }

    @Test func aLaneIsMeasuredByItsWidestPointOrItsCaption() throws {
        let m = map([point("a", 0), point("b", 0), point("c", 1)], [], lanes: 2, pivot: 0)
        #expect(try MapLayout.laneWidths(m, points: ["a": 100, "b": 140.2, "c": 30], captions: [50, 60]) == [141, 60])
        #expect(throws: MapFault.self) { try MapLayout.laneWidths(m, points: ["a": 1], captions: [0, 0]) }
        #expect(throws: MapFault.self) { try MapLayout.laneWidths(m, points: ["a": 1, "b": 1, "c": 1], captions: [0]) }
        #expect(MapLayout.overflow([100, 100], room: 100) == 148)
    }

    @Test func theLanesAreCentredWithAClampedGap() {
        let wide = MapLayout.horizontal([100, 100, 100], width: 1400, t)
        #expect(wide.gap == 320 && wide.x[0] + wide.x[2] + 100 == 1400)
        #expect(MapLayout.horizontal([100, 100, 100], width: 1000, t).gap == 310)
        #expect(MapLayout.horizontal([300, 300, 300], width: 1000, t).gap == 48)
        #expect(MapLayout.horizontal([10], width: 100, t).width == 560)
    }

    @Test func aPointStandsByItsLanesRole() {
        #expect((0..<3).map { MapLayout.role(of: $0, lanes: 3) } == [.endLeft, .pill, .endRight])
        #expect(MapLayout.place(.endLeft, laneX: 100, laneWidth: 200, width: 120) == .init(left: 180, width: nil, portLeft: nil, portRight: 304))
        #expect(MapLayout.place(.pill, laneX: 100, laneWidth: 200, width: 120) == .init(left: 100, width: 200, portLeft: 100, portRight: 300))
        #expect(MapLayout.place(.endRight, laneX: 100, laneWidth: 200, width: 120) == .init(left: 100, width: nil, portLeft: 96, portRight: nil))
        func caption(_ role: MapLayout.Role, _ x: Double) -> Double { MapLayout.captionX(role, laneX: x, laneWidth: 200, width: 50, canvas: 1000, padX: 40) }
        #expect(caption(.endLeft, 100) == 250 && caption(.endRight, 100) == 100 && caption(.pill, 100) == 175 && caption(.endRight, 990) == 910)
    }

    @Test func theFocusLightsThePathsThroughAPointAndTheWordsAroundIt() throws {
        let m = map([point("a", 0), point("b", 1), point("c", 2), point("d", 1)], [edge("b", "a"), edge("b", "c", chip: true), edge("a", "d")], lanes: 3, pivot: 1)
        let edges = try MapLayout.orient(m)
        #expect(edges[0].left == "a" && edges[0].right == "b")
        #expect(MapLayout.paths(through: "b", edges) == .init(points: ["a", "b", "c"], edges: [0, 1]))
        let d = MapLayout.paths(through: "d", edges)
        #expect(MapLayout.chips(edges, focus: nil, hover: nil) == [1] && MapLayout.chips(edges, focus: d, hover: nil) == [] && MapLayout.chips(edges, focus: d, hover: "d") == [2])
        #expect(throws: MapFault.self) { try MapLayout.orient(map([point("a", 0)], [edge("a", "gone")], lanes: 1, pivot: 0)) }
    }
}
