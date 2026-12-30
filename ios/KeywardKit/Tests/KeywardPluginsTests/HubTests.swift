import Foundation
import KeywardKit
import Testing
@testable import KeywardPlugins

/// Lets everything that can run, run.
@MainActor private func settle() async { for _ in 0..<300 { await Task.yield() } }

private final class QuietScreens: PluginScreens {
    let declared: PluginPlaces?
    init(_ declared: PluginPlaces?) { self.declared = declared }
    func view(_: String) async throws -> ScreenPage { try JSON(parsing: #"{"title":null,"body":[]}"#).read() }
    func act(_: String, payload _: JSON, form _: [String: String]?, fill _: ScreenFill?, lane _: Lane) async throws -> ScreenReply { try JSON(parsing: "{}").read() }
    func places() async throws -> PluginPlaces { if let declared { declared } else { throw PluginRefusal("err.down") } }
}

@MainActor private final class FakeSource: PluginSource {
    let (states, say) = AsyncStream.makeStream(of: PluginsState.self)
    var screens: [String: PluginPlaces] = [:]
    var enabled: [(String, [PluginPermission])] = [], opened = 0, switched = 0
    var refuses = false
    func unlock(by _: PluginUnlock) async throws { opened += 1; if refuses { throw PluginRefusal("err.noFinger") } }
    func switchAccount() async throws { switched += 1 }
    func enable(_ id: String, agreed: [PluginPermission]) async throws { enabled.append((id, agreed)) }
    var disabled: [String] = []
    func disable(_ id: String) async throws {
        if refuses { throw PluginRefusal("err.noFinger") }
        disabled.append(id)
        say.yield(.ready([info(id, enabled: false)]))
    }
    func screens(of id: String) async throws -> any PluginScreens { QuietScreens(screens[id]) }
    func words(of id: String, language: String) async throws -> JSON { id.isEmpty ? ["err.noFinger": "No finger", "notice.gone": "{what} is gone"] : language == "ru" ? ["ssh.hosts": "Хосты"] : ["ssh.hosts": "Hosts"] }
}

private func info(_ id: String, enabled: Bool = true) -> PluginInfo {
    PluginInfo(id: id, title: id.uppercased(), icon: "terminal", version: "0.2.0", about: .raw(""), permissions: [.entries, .network], added: [], isUnverified: false, isEnabled: enabled)
}

private let locked = PluginsState.locked(touchID: true, pin: false)

@MainActor @Suite struct HubTests {
    private let source = FakeSource()
    private let hub: PluginHub

    init() throws {
        source.screens["ssh"] = try Stand("ssh").json["places"].read()
        hub = PluginHub(source: source, language: "en") { _ in try await Task.sleep(for: .seconds(3600)) }
    }

    @Test func placesAreReadOnlyOfWhatIsTurnedOn() async throws {
        hub.start()
        source.say.yield(.ready([info("ssh"), info("kube", enabled: false)]))
        await settle()
        #expect(hub.places["ssh"]?.places.count == 5 && hub.places["kube"] == nil)
        #expect(hub.say(.key("ssh.hosts"), of: "ssh") == "Hosts")
        await hub.speak("ru")
        #expect(hub.say(.key("ssh.hosts"), of: "ssh") == "Хосты")
    }

    @Test func nothingOfALockedVaultStays() async {
        hub.start()
        source.say.yield(.ready([info("ssh")]))
        await settle()
        #expect(hub.store("ssh", "hosts") != nil)
        source.say.yield(locked)
        await settle()
        #expect(hub.places.isEmpty && hub.store("ssh", "hosts") == nil && hub.state == locked)
    }

    @Test func aStoreIsTheSameWhileThePlaceIsOpenAndKnowsNewPlaces() async {
        hub.start()
        source.say.yield(.ready([info("ssh")]))
        await settle()
        #expect(hub.store("ssh", "hosts") === hub.store("ssh", "hosts"))
        #expect(hub.store("ssh", "nowhere") == nil)
    }

    @Test func whatIsAgreedToIsWhatWasShown() async {
        hub.start()
        source.say.yield(.ready([info("kube", enabled: false)]))
        await settle()
        await hub.enable(info("kube", enabled: false))
        #expect(source.enabled.map(\.0) == ["kube"] && source.enabled.first?.1 == [.entries, .network])
    }

    @Test func aPluginTurnedOffLosesItsScreensAndARefusedOneKeepsThem() async {
        hub.start()
        source.say.yield(.ready([info("ssh")]))
        await settle()
        let hosts = hub.store("ssh", "hosts")
        source.refuses = true
        #expect(await hub.disable("ssh") == .key("err.noFinger"))
        await settle()
        #expect(hosts != nil && hub.store("ssh", "hosts") === hosts && source.disabled.isEmpty && !hub.isBusy)
        #expect(hub.refusal == nil, "it was given back, not left for another plugin's page")
        source.refuses = false
        #expect(await hub.disable("ssh") == nil)
        await settle()
        #expect(source.disabled == ["ssh"] && hub.places.isEmpty && hub.store("ssh", "hosts") == nil && hub.plugin("ssh")?.isEnabled == false)
    }

    @Test func aRefusalIsSaidAndTheStateStands() async {
        hub.start()
        source.say.yield(locked)
        await settle()
        source.refuses = true
        await hub.unlock(by: .touchID)
        #expect(hub.refusal == .key("err.noFinger") && hub.state == locked && !hub.isBusy)
        #expect(hub.say(.key("err.noFinger"), of: "") == "No finger", "a locked daemon has its words too")
        source.say.yield(.locked(touchID: false, pin: false))
        await settle()
        #expect(hub.refusal != nil, "the daemon looked at again does not take it away")
        source.say.yield(.ready([]))
        await settle()
        #expect(hub.refusal == nil)
    }

    @Test func whatIsTurnedOffIsSpokenOfAndTheAppSpeaksForASilentDaemon() async {
        hub.start()
        source.say.yield(.ready([info("ssh", enabled: false)]))
        await settle()
        #expect(hub.say(.key("ssh.hosts"), of: "ssh") == "Hosts" && hub.places.isEmpty)
        #expect(hub.render("ssh.hosts") == "Hosts")
        #expect(hub.render(#"notice.gone {"what":"ssh.hosts"}"#) == "ssh.hosts is gone")
        #expect(hub.render("A sentence {as it is}") == "A sentence {as it is}")
        #expect(hub.say(.key("err.daemonSilent"), of: "ssh") == "err.daemonSilent")
        let spoken = PluginHub(source: source, language: "en", own: { "app: \($0)" })
        #expect(spoken.say(.key("err.daemonSilent"), of: "") == "app: daemonSilent")
        hub.stop()
        #expect(hub.state == .unknown)
    }

    @Test func aPluginThatDoesNotAnswerSaysSoAndTheOthersStand() async throws {
        hub.start()
        source.say.yield(.ready([info("ssh"), info("kube")]))
        await settle()
        #expect(hub.refusals["kube"] == .key("err.down") && hub.places["ssh"] != nil)
    }

    @Test func aWeightyRightIsTheOneThatCanCarrySecretsAway() {
        #expect(PluginPermission.weighty(in: [.secrets, .network, .notices]) == [.secrets])
        #expect(PluginPermission.weighty(in: [.secrets, .notices]).isEmpty)
    }
}

@Suite struct PluginWordsTests {
    private let words = PluginWords(["ssh.hosts": "Hosts", "ssh.on": "{what} on {host}", "short": "Short", "n": ["one": "{n} key", "few": "{n} few", "many": "{n} many", "other": "{n} keys"]], plugin: "ssh", language: "en")

    @Test func argumentsStandInTheirPlaces() {
        #expect(words.say(.key("ssh.on", args: ["what": ["key": "ssh.hosts"], "host": "db-1"])) == "Hosts on db-1")
        #expect(words.say(.key("ssh.on", args: ["what": 3, "host": ["raw": "{what}"]])) == "3 on {what}", "what came with the data is not a template")
        #expect(words.say(.key("ssh.on", args: ["what": ["list": ["a", "b", ["raw": "c"]]], "host": "h"])) == "a, b, and c on h")
    }
    @Test func aBareKeyIsFoundByItsPluginToo() { #expect(words.say(.key("ssh.short")) == "Short") }
    @Test func countedWordsFollowTheLanguage() {
        #expect(words.say(.key("n", args: ["n": 1])) == "1 key" && words.say(.key("n", args: ["n": 5])) == "5 keys")
        let ru = PluginWords(["n": ["one": "ключ", "few": "ключа", "many": "ключей"]], plugin: "ssh", language: "ru")
        #expect([1, 2, 5, 11, 12, 21, 24, 111].map { ru.say(.key("n", args: ["n": .int($0)])) } == ["ключ", "ключа", "ключей", "ключей", "ключей", "ключ", "ключа", "ключей"])
    }
    @Test func aWordNobodyHasIsItsKey() { #expect(words.say(.key("ssh.none")) == "ssh.none") }
}

@Suite struct TrailTests {
    private let places: PluginPlaces
    init() throws { places = try Stand("ssh").json["places"].read() }
    private static let db = "host/db-1.prod.demo.example:2222"

    @Test func aPlaceWithRowsTakesTheColumnAndALeafOnlyThePage() {
        var trail = PlaceTrail()
        trail.go(to: .place("hosts"), in: places)
        #expect(trail.column == "hosts" && trail.open == .place("hosts"))
        trail.go(to: .place(Self.db), in: places)
        #expect(trail.column == "hosts" && trail.open == .place(Self.db))
        #expect(places.path(to: Self.db).map(\.id) == ["", "hosts", Self.db])
    }
    @Test func upLeavesThePlaceChosenInTheColumnAbove() {
        var trail = PlaceTrail()
        trail.go(to: .place("hosts"), in: places)
        trail.up(in: places)
        #expect(trail.column == "" && trail.open == .place("hosts"))
        #expect(!trail.canGoUp)
    }
    @Test func aJumpDeepOpensTheColumnItStandsInAndBackReturns() {
        var trail = PlaceTrail()
        trail.go(to: .place(Self.db), in: places)
        #expect(trail.column == "hosts")
        trail.go(to: .item("key-prod"), in: places)
        #expect(trail.open == .item("key-prod") && trail.column == "hosts")
        trail.back(in: places)
        #expect(trail.open == .place(Self.db))
        trail.back(in: places)
        #expect(trail.column == "" && trail.open == .place("") && !trail.canGoBack)
    }
    @Test func whenThePlaceIsGoneTheNearestAboveStands() throws {
        var trail = PlaceTrail()
        trail.go(to: .place(Self.db), in: places)
        var fewer = places
        fewer.places.removeAll { $0.id == Self.db }
        trail.settle(in: fewer)
        #expect(trail.open == .place("hosts") && trail.column == "hosts")
        fewer.places.removeAll { $0.id == "hosts" }
        trail.settle(in: fewer)
        #expect(trail.open == .place("") && trail.column == "")
    }
    @Test func rowsAreWhatThePlaceDeclaresElseWhatLivesInIt() throws {
        #expect(places.rows(under: "").count == 4)
        var bare = places
        bare.root.kids = []
        #expect(bare.rows(under: "").count == 3)
        #expect(bare.rows(under: "nowhere").isEmpty)
    }
    @Test func theVerbsOfATargetComeWithWhatTheyDoThere() {
        #expect(places.verbs(on: .place(Self.db)).first?.action.payload["entry_id"] == "key-prod")
        #expect(places.verbs(on: .place("map")).isEmpty)
    }
}
