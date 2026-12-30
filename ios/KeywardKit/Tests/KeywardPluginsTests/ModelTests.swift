import Foundation
import KeywardKit
import Testing
@testable import KeywardPlugins

/// The JSON of `crates/ui` read and written back the same.
@Suite struct ModelTests {
    private func same<T: Codable>(_ json: JSON, as _: T.Type, _ where_: String) throws {
        #expect(try JSON(encoding: json.read(T.self)) == json, "\(where_)")
    }

    @Test(arguments: Stand.names) func everyRecordedAnswerIsReadAndWrittenBackTheSame(_ name: String) throws {
        let stand = try Stand(name)
        var kinds: [ScreenNode] = []
        #expect(!stand.views.isEmpty && !stand.acts.isEmpty)
        for (route, json) in stand.views {
            try same(json, as: ScreenPage.self, "\(name) \(route)")
            kinds += try json.read(ScreenPage.self).body.flatMap(\.deep)
        }
        for act in stand.acts {
            let reply = act["reply"]
            try same(reply, as: ScreenReply.self, "\(name) \(act["op"])")
            let r = try reply.read(ScreenReply.self)
            kinds += [r.drawer, r.dialog].compactMap { $0 }.flatMap(\.body).flatMap(\.deep)
            if !r.data["body"].isNull {
                try same(r.data, as: TabBody.self, "\(name) \(act["op"]) body")
                kinds += try r.data.read(TabBody.self).body.flatMap(\.deep)
            }
        }
        for case .unsupported(let u) in kinds { Issue.record("\(name): \(u.type) \(u.reason)") }
        for case .form(let f) in kinds { for case .unsupported(let u) in f.fields.map(\.kind) { Issue.record("\(name): field \(u.type)") } }
        if !stand.json["places"].isNull {
            try same(stand.json["places"], as: PluginPlaces.self, "\(name) places")
            try stand.json["places"].read(PluginPlaces.self).check()
        }
        for chunk in stand.json["chunks"].array { _ = try chunk.read(TerminalChunk.self) }
    }

    @Test func theRecordsHoldEveryKindOfNodeButSelectAndBusy() throws {
        var seen: Set<String> = []
        func walk(_ json: JSON) {
            if let type = json["type"].text { seen.insert(type) }
            if case .object(let o) = json { o.values.forEach(walk) }
            json.array.forEach(walk)
        }
        for name in Stand.names { walk(try Stand(name).json) }
        let nodes: Set = ["section", "list", "cards", "table", "tabs", "form", "pre", "editor", "terminal", "danger", "chips", "actions", "alert", "empty"]
        #expect(nodes.isSubset(of: seen), "missing \(nodes.subtracting(seen))")
    }

    @Test(arguments: [
        #"{"type":"select","id":"ns","icon":"folder","title":{"key":"ns"},"value":"a","options":[["a",{"raw":"a"}],["b",{"key":"b"}]],"action":{"op":"ns"}}"#,
        #"{"type":"busy","text":{"key":"wait","args":{"names":["a",{"key":"b"}],"n":2}}}"#,
        #"{"type":"alert","text":{"raw":"x"},"tone":"bad"}"#,
        #"{"type":"terminal","open":{"op":"o"},"read":"r","write":"w","resize":"s","close":"c"}"#,
        #"{"type":"form","fields":[{"id":"n","label":{"raw":"n"},"kind":{"kind":"item","item_kind":"note"}},{"id":"t","label":{"raw":"t"},"kind":{"kind":"tags","options":["a"]},"value":"a,b"}],"submit":{"title":{"raw":"go"},"icon":"check","busy":true,"disabled":true,"tone":"accent","primary":true,"action":{"op":"x","twice":true,"fill":{"entry_id":"e","fields":["share 1"],"into":"shares"}}}}"#,
        #"{"type":"list","rows":[{"key":"k","icon":"i","tone":"warn","busy":true,"title":{"raw":"t"},"mono":true,"subtitle":{"raw":"s"},"note":{"raw":"n"},"code":"SHA256:x","at":1790000000,"open":{"op":"o"}}]}"#,
    ]) func aNodeNotInTheRecordsIsWrittenBackTheSame(_ text: String) throws {
        let json = try JSON(parsing: text)
        if case .unsupported(let u) = try json.read(ScreenNode.self) { Issue.record("\(u)") }
        try same(json, as: ScreenNode.self, text)
    }

    @Test func aPageWritesAnAbsentTitleAsNullAndLeavesTheUsualOut() throws {
        // `Page::title` has no `skip_serializing_if`; everything else that is usual is left out.
        let json = try JSON(parsing: #"{"title":null,"switcher":{"current":"a","items":[{"key":"a","label":{"raw":"A"},"dot":"ok","route":"r/a"}],"add":{"title":{"raw":"+"},"icon":"plus","action":{"op":"add"}},"all":{"key":"*","label":{"raw":"All"},"route":""}},"crumb":{"label":{"raw":"back"},"action":{"op":"go"}},"body":[],"refresh_ms":500}"#)
        try same(json, as: ScreenPage.self, "page")
        #expect(try json.read(ScreenPage.self).buttons.map(\.action.op) == ["add"])
        #expect(try JSON(encoding: JSON.object([:]).read(ScreenReply.self)) == [:])
        #expect(try JSON(parsing: #"{"op":"x","payload":null,"twice":false}"#).read(ScreenAction.self) == ScreenAction(op: "x"))
        let check = try JSON(parsing: #"{"before":null,"after":"kind: Pod"}"#)
        try same(check, as: EditorCheck.self, "check")
    }

    @Test func whatIsNotKnownStandsInItsPlaceAndThePageLives() throws {
        let json = try JSON(parsing: #"""
        {"title":{"raw":"t"},"body":[
          {"type":"marquee","speed":3},
          {"type":"section","title":{"raw":"s"},"icon":"i","body":[{"type":"table","id":"t","columns":[],"rows":[]},{"type":"pre","text":"still here"}]},
          {"type":"alert","text":{"raw":"x"},"tone":"violet"},
          {"type":"table","id":"t","columns":[{"id":"a","title":{"raw":"a"}}],"rows":[{"key":"k","cells":{"a":{"type":"sparkline","points":[1]}}}]},
          {"type":"form","fields":[{"id":"c","label":{"raw":"c"},"kind":{"kind":"colour"}},{"id":"i","label":{"raw":"i"},"kind":{"kind":"item","item_kind":"passport"}}],"submit":{"title":{"raw":"go"},"action":{"op":"x"}}},
          {"type":"pre","text":7}, "not a node", {}
        ]}
        """#)
        let page = try json.read(ScreenPage.self)
        guard case .unsupported(let marquee) = page.body[0], case .section(let section) = page.body[1], case .unsupported(let table) = section.body[0],
              case .alert(_, let tone) = page.body[2], case .table(let cells) = page.body[3], case .unsupported(let cell)? = cells.rows[0].cells["a"],
              case .form(let form) = page.body[4], case .unsupported(let field) = form.fields[0].kind, case .unsupported = form.fields[1].kind,
              case .unsupported(let pre) = page.body[5], case .unsupported = page.body[6], case .unsupported = page.body[7]
        else { Issue.record("\(page.body)"); return }
        #expect(marquee.type == "marquee" && marquee.reason == .unknown)
        #expect(table.reason == .malformed("columns") && section.body[1] == .pre("still here"))
        #expect(tone.rawValue == "violet" && cell.type == "sparkline" && field.type == "colour")
        #expect(pre.reason == .malformed("text"))
        #expect(try JSON(encoding: page) == json, "what is not understood is written back as it came")
    }

    @Test func aSecretIsNeverEchoedAndASwitchIsOnlyOnOrOff() throws {
        func field(_ kind: String, _ value: String) throws -> ScreenField {
            try JSON(parsing: #"{"id":"x","label":{"raw":"x"},"kind":{"kind":"\#(kind)"},"value":"\#(value)"}"#).read()
        }
        let secret = try field("secret", "hunter2")
        #expect(secret.value == nil && !String(reflecting: secret).contains("hunter2"))
        #expect(try field("toggle", "true").kind == .toggle)
        guard case .unsupported = try field("toggle", "yes").kind else { Issue.record("a switch set to \"yes\" was read"); return }
    }

    @Test func whereItBrokeIsSaidWithoutTheValues() throws {
        let json = try JSON(parsing: #"{"type":"list","rows":[{"key":"k","icon":"i","title":{"raw":"t"},"at":"hunter2"}]}"#)
        guard case .unsupported(let u) = try json.read(ScreenNode.self) else { Issue.record("read"); return }
        #expect(u.reason == .malformed("rows.0.at") || u.reason == .malformed("rows.Index 0.at"), "\(u.reason)")
    }
}
