import KeywardKit
import Testing
@testable import KeywardPlugins

/// The cases of `crates/ui/src/places.rs`.
@Suite struct PlacesTests {
    private func sample() throws -> PluginPlaces {
        try JSON(parsing: #"""
        {"root":{"id":"","icon":"terminal","title":{"key":"p.title"},"level":"critical","kids":[{"type":"place","id":"hosts"},{"type":"gap"},{"type":"place","id":"map"}]},
         "places":[
          {"id":"hosts","parent":"","icon":"server","title":{"key":"p.hosts"},"level":"critical","kids":[{"type":"heading","title":{"raw":"prod"}},{"type":"place","id":"host/db-1"},{"type":"item","id":"key-1"}]},
          {"id":"host/db-1","parent":"hosts","icon":"server","title":{"raw":"db-1"},"level":"critical","find":{"group":"hosts","kind":"host","words":"db-1 root"},"page":{"primary":"check","map":true,"sections":[]},"screen":"host/db-1"},
          {"id":"map","parent":"","icon":"map","title":{"key":"p.map"},"level":"critical","map":true}],
         "lines":[{"from":"host/db-1","item":"key-1","kind":"refused","level":"critical","words":{"raw":"refused"},"short":{"raw":"refused"}}],
         "verbs":[{"id":"check","name":{"key":"p.check"},"icon":"refresh","uses":[{"on":{"place":""},"action":{"op":"run"}},{"on":{"place":"host/db-1"},"action":{"op":"run"}},{"on":{"item":"key-1"},"action":{"op":"run","payload":{"entry_id":"key-1"}}}],"preview":{"lede":{"key":"p.lede"},"go":{"key":"p.check"}}}],
         "topology":{"title":{"key":"p.map"},"place":{"key":"p.title"},"lanes":[{"raw":"keys"},{"raw":"hosts"}],"pivot":1,
          "points":[{"at":{"item":"key-1"},"lane":0},{"at":{"place":"host/db-1"},"lane":1}],
          "edges":[{"a":{"item":"key-1"},"b":{"place":"host/db-1"},"kind":"refused","level":"critical","words":{"raw":"x"},"chip":true}]}}
        """#).read()
    }

    @Test func aWholeDeclarationHolds() throws {
        let p = try sample()
        try p.check()
        #expect(p.screens == ["host/db-1": "host/db-1"])
        #expect(p.places[0].kids[0] == .heading(.raw("prod")) && p.places[0].kids[2] == .item(id: "key-1", sub: nil))
        #expect(p.verbs[0].uses[2].on == .item("key-1"))
    }

    @Test func aBrokenDeclarationFailsByName() throws {
        let cases: [(String, (inout PluginPlaces) -> Void)] = [
            ("declared twice", { $0.places.append($0.places[0]) }),
            ("not declared", { $0.places[1].parent = "nowhere" }),
            ("lives under itself", { $0.places[0].parent = "host/db-1" }),
            ("a row of", { $0.root.kids.append(.place(id: "ghost", sub: nil)) }),
            ("offers the verb", { $0.places[1].page?.more.append("ghost") }),
            ("does not apply there", { $0.verbs[0].uses.removeAll { $0.on == .place("host/db-1") } }),
            ("there is n", { $0.topology = nil }),
            ("stands in lane", { $0.topology?.points[0].lane = 9 }),
            ("not both on it", { $0.topology?.points.removeLast() }),
            ("applies twice", { $0.verbs[0].uses.append($0.verbs[0].uses[0]) }),
            ("has an id or a parent", { $0.root.id = "root" }),
            ("a line comes from", { $0.lines[0].from = "ghost" }),
            ("opened by two places", { $0.places[0].screen = "host/db-1" }),
            ("is direct and has no screen", { $0.places[0].direct = true }),
            ("opens a screen", { $0.places[2].screen = "map" }),
        ]
        for (want, spoil) in cases {
            var p = try sample()
            spoil(&p)
            let fault = #expect(throws: PlacesFault.self, "\(want)") { try p.check() }
            #expect(fault?.description.contains(want) == true, "expected \"\(want)\", got \"\(fault?.description ?? "")\"")
        }
    }

    @Test func theWorstLevelWins() {
        #expect(PlaceLevel.worst(of: [.healthy, .warning, .unknown]) == .warning)
        #expect(PlaceLevel.worst(of: [.healthy, .critical]) == .critical)
        #expect(PlaceLevel.worst(of: []) == .unknown)
        #expect(PlaceLevel(rawValue: "on fire") > .healthy && !PlaceLevel(rawValue: "on fire").isLoud)
    }

    @Test func anUnknownRowOrBlockDoesNotTakeThePlacesDown() throws {
        let kid = try JSON(parsing: #"{"type":"carousel","id":"x"}"#)
        guard case .unsupported(let u) = try kid.read(PlaceKid.self) else { Issue.record("read"); return }
        #expect(u.type == "carousel")
        #expect(try JSON(encoding: kid.read(PlaceKid.self)) == kid)
        guard case .unsupported = try JSON(parsing: #"{"type":"chart"}"#).read(PlaceBlock.self) else { Issue.record("read"); return }
    }
}
