import Foundation
import KeywardKit
import Testing
@testable import KeywardPlugins

/// A plugin that answers when the test says so.
@MainActor private final class FakeScreens: PluginScreens {
    struct Act: Hashable { let op: String, payload: JSON, form: [String: String]?, fill: ScreenFill?, lane: Lane }
    var views: [String] = [], acts: [Act] = [], placesRead = 0
    var onView: (String) async throws -> ScreenPage = { try page(#"{"title":{"raw":"\#($0)"},"body":[]}"#) }
    var onAct: (Act) async throws -> ScreenReply = { _ in try reply("{}") }
    var declared: PluginPlaces

    init(_ places: PluginPlaces) { declared = places }
    func view(_ route: String) async throws -> ScreenPage { views.append(route); return try await onView(route) }
    func act(_ op: String, payload: JSON, form: [String: String]?, fill: ScreenFill?, lane: Lane) async throws -> ScreenReply {
        let act = Act(op: op, payload: payload, form: form, fill: fill, lane: lane)
        acts.append(act)
        return try await onAct(act)
    }
    func places() async throws -> PluginPlaces { placesRead += 1; return declared }
}

/// Time that passes when the test says so.
@MainActor private final class Clock {
    private var waits: [Int: (Duration, CheckedContinuation<Void, any Error>)] = [:]
    private var next = 0
    var pending: [Duration] { waits.sorted { $0.key < $1.key }.map(\.value.0) }

    func wait(_ d: Duration) async throws {
        next += 1
        let id = next
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled { c.resume(throwing: CancellationError()) } else { waits[id] = (d, c) }
            }
        } onCancel: { Task { @MainActor in self.waits.removeValue(forKey: id)?.1.resume(throwing: CancellationError()) } }
    }
    func pass() { let all = waits; waits = [:]; all.values.forEach { $0.1.resume() } }
}

/// An answer the test lets through.
@MainActor private final class Gate {
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false
    func wait() async { if !isOpen { await withCheckedContinuation { waiting.append($0) } } }
    func open() { isOpen = true; waiting.forEach { $0.resume() }; waiting = [] }
}

private func page(_ json: String) throws -> ScreenPage { try JSON(parsing: json).read() }
private func reply(_ json: String) throws -> ScreenReply { try JSON(parsing: json).read() }
private func button(_ action: String, _ more: String = "") throws -> ScreenButton { try JSON(parsing: #"{"title":{"raw":"b"},"action":\#(action)\#(more)}"#).read() }

/// Lets everything that can run, run.
@MainActor private func settle() async { for _ in 0..<200 { await Task.yield() } }

@MainActor @Suite struct ScreenStoreTests {
    private let clock = Clock()
    private let fake: FakeScreens
    private let memory = ScreenMemory()
    private let store: ScreenStore
    private final class Events { var all: [ScreenEvent] = [] }
    private let events = Events()

    private static let declared = #"""
    {"root":{"id":"","icon":"i","title":{"raw":"SSH"},"level":"healthy","screen":"list"},
     "places":[{"id":"host","parent":"","icon":"i","title":{"raw":"h"},"level":"healthy","screen":"host/1"},
               {"id":"direct","parent":"","icon":"i","title":{"raw":"d"},"level":"healthy","screen":"conn/a","direct":true}]}
    """#

    init() throws {
        let places: PluginPlaces = try JSON(parsing: Self.declared).read()
        fake = FakeScreens(places)
        let clock = clock, events = events
        store = ScreenStore(plugin: "ssh", place: "", places: places, route: "list", screens: fake, memory: memory) { try await clock.wait($0) }
        store.onEvent = { events.all.append($0) }
    }

    // MARK: The page

    @Test func thePageIsAskedWhenShownAndAgainOnlyAfterItsAnswer() async throws {
        let gate = Gate()
        fake.onView = { _ in await gate.wait(); return try page(#"{"title":null,"body":[],"refresh_ms":2000}"#) }
        #expect(fake.views.isEmpty)
        store.appear()
        await settle()
        #expect(store.isWaiting && fake.views == ["list"] && clock.pending.isEmpty, "no clock runs while the answer is awaited")
        gate.open()
        await settle()
        #expect(store.page != nil && !store.isWaiting && clock.pending == [.seconds(2)])
        clock.pass()
        await settle()
        #expect(fake.views.count == 2)
    }

    @Test func aPageIsNotAskedOftenerThanTwiceASecond() async throws {
        fake.onView = { _ in try page(#"{"title":null,"body":[],"refresh_ms":1}"#) }
        store.appear()
        await settle()
        #expect(clock.pending == [ScreenStore.leastRefresh])
    }

    @Test func aHiddenWindowAsksNothingAndAsksAtOnceWhenItIsBack() async throws {
        fake.onView = { _ in try page(#"{"title":null,"body":[],"refresh_ms":2000}"#) }
        store.appear()
        await settle()
        store.isActive = false
        clock.pass()
        await settle()
        #expect(fake.views.count == 1 && clock.pending.isEmpty)
        store.isActive = true
        await settle()
        #expect(fake.views.count == 2)
        // Back before the time has passed: the clock goes on.
        store.isActive = false
        store.isActive = true
        await settle()
        #expect(fake.views.count == 2 && clock.pending.count == 1)
    }

    @Test func aRefusalIsSaidOverTheLastPageAndTheAskingGoesOn() async throws {
        fake.onView = { _ in try page(#"{"title":{"raw":"one"},"body":[],"refresh_ms":1000}"#) }
        store.appear()
        await settle()
        fake.onView = { _ in throw PluginRefusal(#"err.down {"host":"a"}"#) }
        clock.pass()
        await settle()
        #expect(store.page?.title == .raw("one") && store.refusal == .key("err.down", args: ["host": "a"]))
        #expect(clock.pending.count == 1)
        fake.onView = { _ in try page(#"{"title":{"raw":"two"},"body":[]}"#) }
        clock.pass()
        await settle()
        #expect(store.page?.title == .raw("two") && store.refusal == nil && clock.pending.isEmpty)
    }

    @Test func aLateAnswerOfARouteThatWasLeftIsDropped() async throws {
        let gate = Gate()
        fake.onView = { route in
            if route == "list" { await gate.wait() }
            return try page(#"{"title":{"raw":"\#(route)"},"body":[],"refresh_ms":1000}"#)
        }
        store.appear()
        await settle()
        store.open("other")
        await settle()
        gate.open()
        await settle()
        #expect(store.page?.title == .raw("other") && store.pageRoute == "other")
        #expect(clock.pending.count == 1, "the left route does not go on asking")
    }

    @Test func aScreenThatWasLeftShowsNothingLateAndKeepsItsRoute() async throws {
        let gate = Gate()
        fake.onView = { _ in await gate.wait(); return try page(#"{"title":null,"body":[],"refresh_ms":1000}"#) }
        store.open("deep")
        store.appear()
        await settle()
        store.disappear()
        gate.open()
        await settle()
        #expect(store.page == nil && clock.pending.isEmpty && store.route == "deep")
        store.appear()
        await settle()
        #expect(store.page != nil && fake.views == ["deep", "deep"])
    }

    // MARK: Actions

    @Test func anActionAskedTwiceIsArmedForThreeSeconds() async throws {
        let b = try button(#"{"op":"del","twice":true}"#)
        #expect(await store.press(b) == .armed)
        await settle()
        #expect(store.armed == b.action && fake.acts.isEmpty && clock.pending == [.seconds(3)])
        clock.pass()
        await settle()
        #expect(store.armed == nil)
        #expect(await store.press(b) == .armed)
        guard case .done = await store.press(b) else { Issue.record("not done"); return }
        #expect(fake.acts.map(\.op) == ["del"] && store.armed == nil)
    }

    @Test func anActionWithAWordWaitsForExactlyThatWord() async throws {
        let b = try button(#"{"op":"wipe","confirm":"prod"}"#)
        #expect(await store.press(b) == .needsWord("prod"))
        #expect(await store.press(b, typed: "Prod") == .needsWord("prod"))
        #expect(fake.acts.isEmpty)
        guard case .done = await store.press(b, typed: "prod") else { Issue.record("not done"); return }
        #expect(fake.acts.count == 1)
    }

    @Test func aButtonThatIsOffOrUnderWayIsNotPressed() async throws {
        #expect(try await store.press(button(#"{"op":"x"}"#, #","disabled":true"#)) == .ignored)
        #expect(try await store.press(button(#"{"op":"x"}"#, #","busy":true"#)) == .ignored)
        let gate = Gate(), b = try button(#"{"op":"slow"}"#)
        fake.onAct = { _ in await gate.wait(); return try reply("{}") }
        let first = Task { await store.press(b) }
        await settle()
        #expect(store.running == [b.action])
        #expect(await store.press(b) == .ignored)
        gate.open()
        guard case .done = await first.value else { Issue.record("not done"); return }
        #expect(store.running.isEmpty && fake.acts.count == 1)
    }

    @Test func aFillNamesTheFieldsAndNothingElse() async throws {
        await store.press(try button(#"{"op":"rekey","payload":{"id":1},"fill":{"entry_id":"e","fields":["share 1"],"into":"shares"}}"#))
        #expect(fake.acts == [.init(op: "rekey", payload: ["id": 1], form: nil, fill: ScreenFill(entryID: "e", fields: ["share 1"], into: "shares"), lane: .input)])
    }

    @Test func aRefusedActionIsSaidAndChangesNothing() async throws {
        fake.onAct = { _ in throw PluginRefusal("no such host") }
        #expect(try await store.press(button(#"{"op":"x"}"#)) == .refused(.raw("no such host")))
        #expect(events.all == [.refused(.raw("no such host"))] && store.running.isEmpty)
    }

    // MARK: Replies

    @Test func aReplyOpensAndClosesTheDrawerAndTheDialogue() async throws {
        store.appear()
        fake.onAct = { a in
            switch a.op {
            case "open": try reply(#"{"drawer":{"title":{"raw":"d"},"body":[]},"dialog":{"title":{"raw":"q"},"body":[]}}"#)
            default: try reply(#"{"close_drawer":true,"close_dialog":true,"toast":{"raw":"saved"}}"#)
            }
        }
        await store.press(try button(#"{"op":"open"}"#))
        #expect(store.drawer?.title == .raw("d") && store.dialog?.title == .raw("q"))
        await store.press(try button(#"{"op":"save"}"#))
        #expect(store.drawer == nil && store.dialog == nil && events.all == [.toast(.raw("saved"))])
    }

    @Test func aReplyGoesToARouteOrStepsToThePlaceThatOpensIt() async throws {
        store.appear()
        fake.onAct = { try reply(#"{"go":"\#($0.op)"}"#) }
        await store.press(try button(#"{"op":"deep"}"#))
        #expect(store.route == "deep" && events.all.isEmpty)
        await store.press(try button(#"{"op":"host/1"}"#))
        #expect(store.route == "deep" && events.all == [.step(place: "host", route: "host/1")])
        // Its own route is not another place's.
        await store.press(try button(#"{"op":"list"}"#))
        #expect(store.route == "list" && events.all.count == 1)
    }

    @Test func aReplyAsksForTheScreenAndThePlacesAgain() async throws {
        store.appear()
        await settle()
        fake.onAct = { _ in try reply(#"{"refresh":true,"item":"key-1"}"#) }
        await store.press(try button(#"{"op":"x"}"#))
        await settle()
        #expect(fake.views.count == 2 && store.epoch == 1 && fake.placesRead == 1)
        #expect(events.all == [.item("key-1"), .places(fake.declared)])
    }

    @Test func aReplyToAScreenThatWasLeftOpensNothing() async throws {
        store.appear()
        let gate = Gate()
        fake.onAct = { _ in await gate.wait(); return try reply(#"{"go":"x","item":"i","drawer":{"title":null,"body":[]},"dialog":{"title":null,"body":[]},"toast":{"raw":"deleted"}}"#) }
        let b = try button(#"{"op":"del"}"#)
        let pressed = Task { await store.press(b) }
        await settle()
        store.disappear()
        gate.open()
        _ = await pressed.value
        #expect(store.drawer == nil && store.dialog == nil && store.route == "list")
        #expect(events.all == [.toast(.raw("deleted"))], "what was done is still said")
    }

    // MARK: Closing

    @Test func theTopmostIsClosedFirst() async throws {
        store.appear()
        fake.onAct = { _ in try reply(#"{"drawer":{"title":null,"body":[]},"dialog":{"title":null,"body":[]}}"#) }
        await store.press(try button(#"{"op":"open"}"#))
        #expect(store.closeTop() && store.dialog == nil && store.drawer != nil)
        #expect(store.closeTop() && store.drawer == nil && store.route != nil)
        #expect(store.closeTop() && store.route == nil && store.page == nil)
        #expect(!store.closeTop())
    }

    @Test func aDirectPlacesScreenIsComeBackToAndFollowsWhatIsDeclared() async throws {
        let s = ScreenStore(plugin: "ssh", place: "direct", places: fake.declared, screens: fake, memory: memory)
        #expect(s.route == "conn/a" && s.isDirect && !s.closeTop())
        s.open("conn/new")
        #expect(!s.isDirect && s.closeTop() && s.route == "conn/a")
        var places = fake.declared
        places.places[1].screen = "conn/b"
        s.declare(places)
        #expect(s.route == "conn/b" && s.isDirect)
        places.places.removeLast()
        s.declare(places)
        #expect(s.route == nil)
    }

    // MARK: Tabs

    private func tabs(_ on: String = "") throws -> ScreenTabs {
        try JSON(parsing: #"{"id":"t",\#(on)"tabs":[{"id":"a","title":{"raw":"A"},"load":{"op":"a"},"refresh_ms":1000},{"id":"b","title":{"raw":"B"},"load":{"op":"b"}},{"id":"c","title":{"raw":"C"},"body":[{"type":"pre","text":"c"}]}]}"#).read()
    }

    @Test func aTabsBodyIsAskedWhenShownKeptWhileAskedAgainAndDroppedWhenLeft() async throws {
        let gate = Gate()
        fake.onAct = { a in
            if a.op == "b" { await gate.wait() }
            return try reply(#"{"data":{"body":[{"type":"pre","text":"\#(a.op)"}]}}"#)
        }
        let t = TabsModel(try tabs(), store: store)
        #expect(t.on == "a" && t.body == nil && fake.acts.isEmpty)
        t.appear()
        await settle()
        #expect(t.body == [.pre("a")] && clock.pending == [.seconds(1)])
        t.pick("b")
        await settle()
        #expect(t.body == nil && clock.pending.isEmpty)
        t.pick("c")
        #expect(t.body == [.pre("c")])
        gate.open()
        await settle()
        #expect(t.body == [.pre("c")] && fake.acts.map(\.op) == ["a", "b"])
        t.pick("a")
        await settle()
        fake.onAct = { _ in throw PluginRefusal("down") }
        clock.pass()
        await settle()
        #expect(t.body == [.pre("a")] && t.refusal == .raw("down") && clock.pending.count == 1, "the last body stays and the asking goes on")
        #expect(events.all.isEmpty)
        #expect(TabsModel(try tabs(), store: store).on == "a", "the tab had on last")
        #expect(TabsModel(try tabs(#""on":"b","#), store: store).on == "b", "the plugin's word goes first")
    }

    @Test func aRefreshAsksTheShownTabAgain() async throws {
        fake.onAct = { a in try reply(a.op == "do" ? #"{"refresh":true}"# : #"{"refresh":true,"data":{"body":[]}}"#) }
        store.appear()
        let t = TabsModel(try tabs(), store: store)
        t.pick("b")
        t.appear()
        await settle()
        #expect(fake.acts.map(\.op) == ["b"], "a load that asks for a refresh does not go round")
        await store.press(try button(#"{"op":"do"}"#))
        await settle()
        #expect(fake.acts.map(\.op) == ["b", "do", "b"])
        t.declare(try tabs(#""on":"c","#))
        #expect(t.on == "c")
    }

    @Test func aTabWithoutABodyInItsAnswerSaysSo() async throws {
        fake.onAct = { _ in try reply(#"{"data":{"rows":1}}"#) }
        let t = TabsModel(try tabs(), store: store)
        t.appear()
        await settle()
        #expect(t.body == nil && t.refusal == .key("err.answerUnreadable"))
    }

    // MARK: Forms

    private func form() throws -> ScreenForm {
        try JSON(parsing: #"""
        {"fields":[{"id":"host","label":{"raw":"h"},"kind":{"kind":"text"},"value":"a"},{"id":"pw","label":{"raw":"p"},"kind":{"kind":"secret"}},
          {"id":"port","label":{"raw":"p"},"kind":{"kind":"number","min":1,"max":65535},"value":"22"},{"id":"on","label":{"raw":"o"},"kind":{"kind":"toggle"}},
          {"id":"key","label":{"raw":"k"},"kind":{"kind":"select","options":[["k1",{"raw":"1"}],["k2",{"raw":"2"}]]}},{"id":"tags","label":{"raw":"t"},"kind":{"kind":"tags","options":["ro-dev","ro-prod","admin"]},"value":"x, y,x"}],
         "submit":{"title":{"raw":"go"},"action":{"op":"save","payload":{"id":1}}}}
        """#).read()
    }

    @Test func aFormIsSentAsWordsAndItsSecretIsEmptied() async throws {
        let f = FormModel(try form(), store: store)
        f["pw"] = "hunter2"
        f["host"] = "b"
        f.addTags("ro-dev, y", to: "tags")
        f.removeTag("x", from: "tags")
        #expect(f.tags("tags") == ["y", "ro-dev"] && f.offers("tags", typed: "RO") == ["ro-prod"])
        var dumped = ""
        dump(f, to: &dumped)
        #expect(!dumped.contains("hunter2"))
        fake.onAct = { _ in throw PluginRefusal("wrong") }
        #expect(await f.send() == .refused(.raw("wrong")))
        #expect(fake.acts.first?.form == ["host": "b", "pw": "hunter2", "port": "22", "on": "false", "key": "k1", "tags": "y,ro-dev"])
        #expect(fake.acts.first?.payload == ["id": 1])
        #expect(f["pw"] == "" && f["host"] == "b" && f.refusal == .raw("wrong"), "what was typed stays, the secret does not")
    }

    @Test func aNumberOutOfItsRangeIsNotSent() async throws {
        let f = FormModel(try form(), store: store)
        f["port"] = "70000"
        #expect(f.problems == ["port": .outOfRange(1, 65535)] && !f.canSend)
        f["port"] = "ssh"
        #expect(f.problems == ["port": .notANumber])
        #expect(await f.send() == .ignored)
        #expect(fake.acts.isEmpty)
        f["port"] = " 2222 "
        _ = await f.send()
        #expect(fake.acts.first?.form?["port"] == "2222")
    }

    @Test func aFormWithAFieldThatIsNotKnownIsNotSent() async throws {
        let f = FormModel(try JSON(parsing: #"{"fields":[{"id":"c","label":{"raw":"c"},"kind":{"kind":"colour"}}],"submit":{"title":{"raw":"go"},"action":{"op":"x"}}}"#).read(), store: store)
        #expect(f.problems == ["c": .unsupported])
        #expect(await f.send() == .ignored)
    }

    @Test func anUntouchedFieldFollowsThePluginAndATypedOneStays() throws {
        let f = FormModel(try form(), store: store)
        f["host"] = "typed"
        f.declare(try JSON(parsing: #"{"fields":[{"id":"host","label":{"raw":"h"},"kind":{"kind":"text"},"value":"new"},{"id":"port","label":{"raw":"p"},"kind":{"kind":"number","min":1,"max":9},"value":"8"}],"submit":{"title":{"raw":"go"},"action":{"op":"x"}}}"#).read())
        #expect(f["host"] == "typed" && f["port"] == "8")
    }

    @Test func aSelectSendsItsValueBesideItsPayload() async throws {
        let s: ScreenSelect = try JSON(parsing: #"{"id":"ns","icon":"i","title":{"raw":"ns"},"value":"a","options":[["a",{"raw":"a"}],["b",{"raw":"b"}]],"action":{"op":"ns","payload":{"c":1}}}"#).read()
        #expect(await store.choose("a", in: s) == .ignored)
        await store.choose("b", in: s)
        #expect(fake.acts.map(\.payload) == [["c": 1, "value": "b"]])
    }

    // MARK: The editor

    @Test func onlyTheTextThatWasCheckedIsApplied() async throws {
        let e = EditorModel(try JSON(parsing: #"{"text":"a: 1","check":{"op":"check","payload":{"id":1}},"apply":{"op":"apply"}}"#).read(), store: store)
        fake.onAct = { a in try reply(a.op == "check" ? #"{"data":{"before":"a: 1\nstatus:\n  x: 1","after":"a: 2"}}"# : "{}") }
        #expect(e.canCheck && !e.canApply)
        e.text = "a: 2"
        await e.check()
        #expect(e.canApply && !e.isNew && e.changes == [DiffLine(kind: .delete, text: "a: 1"), DiffLine(kind: .add, text: "a: 2")])
        e.text = "a: 3"
        #expect(!e.canApply && e.checked == nil)
        // Touched while the check was on its way: the answer is about another text.
        let gate = Gate()
        fake.onAct = { _ in await gate.wait(); return try reply(#"{"data":{"before":null,"after":"a: 3"}}"#) }
        let checking = Task { await e.check() }
        await settle()
        e.text = "a: 4"
        gate.open()
        await checking.value
        #expect(!e.canApply)
        await e.check()
        #expect(e.canApply && e.isNew)
        await e.apply()
        #expect(fake.acts.last == .init(op: "apply", payload: ["text": "a: 4"], form: nil, fill: nil, lane: .input))
        #expect(fake.acts.first?.payload == ["id": 1, "text": "a: 2"] && e.checked == nil)
        e.text = " \n"
        #expect(!e.canCheck)
    }

    @Test func aDiffLeavesOutWhatTheServerFillsIn() {
        let yaml = "kind: Pod\nmetadata:\n  name: a\n  uid: 1\n  managed:\n    uid: 2\nstatus:\n  phase: x\n\nspec: 1"
        #expect(DiffLine.withoutNoise(yaml) == "kind: Pod\nmetadata:\n  name: a\n  managed:\n    uid: 2\nspec: 1")
        #expect(DiffLine.between("a\nb\nc", "a\nc\nd").map(\.kind) == [.same, .delete, .same, .add])
    }

    // MARK: Tables

    @Test func aTableIsFilteredAndSortedHereAndRemembersIt() throws {
        let users: TabBody = try Stand("vaultwarden").reply("users_body").data.read(), orgs: TabBody = try Stand("vaultwarden").reply("orgs_body").data.read()
        guard case .table(let table) = users.body[0], case .table(let second) = orgs.body[0] else { Issue.record("no table"); return }
        let say: (PluginText) -> String = { switch $0 { case .raw(let s): s; case .key(let k, _): k } }
        let t = TableModel(table, store: store)
        #expect(t.rows(say).map(\.key) == ["u1", "u2", "u3", "u4"], "by the first column's words")
        #expect(t.values(of: "tfa").map(\.count) == [2, 2])
        t.setFilter("tfa", "off")
        t.sort(by: "active")
        t.sort(by: "active")
        #expect(t.rows(say).map(\.key) == ["u2", "u3"] && t.sort.descending && t.isFiltered)
        #expect(TableModel(table, store: store).rows(say).map(\.key) == ["u2", "u3"])
        t.resetFilters()
        #expect(t.rows(say).count == 4)
        let o = TableModel(second, store: store)
        o.sort(by: "members")
        #expect(o.rows(say).map(\.key) == ["o1", "o2"], "2 before 10: by the number, not the words")
        memory.forget()
        #expect(!TableModel(table, store: store).isFiltered)
    }
}
