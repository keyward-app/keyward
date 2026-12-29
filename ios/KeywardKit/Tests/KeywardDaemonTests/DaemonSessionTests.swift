#if os(macOS)
import Foundation
import KeywardKdbx
import KeywardKit
@testable import KeywardPlugins
import Testing
@testable import KeywardDaemon

private let me = DaemonAccount(email: "me@example.test", server: "https://vault.example.test")
private let other = DaemonAccount(email: "other@example.test", server: "https://vault.example.test")

/// A daemon with one or two accounts, after `crates/cli/src/daemon.rs`.
private actor FakeDaemon: DaemonCalling {
    var active: DaemonAccount?
    var known: [DaemonAccount] = []
    var open: Set<DaemonAccount> = []
    var fault: DaemonFault?
    var pluginFault: DaemonFault?
    private var gate: (op: String, opens: AsyncStream<Void>)?
    private(set) var asked: [JSON] = []

    init(_ accounts: DaemonAccount..., open: Set<DaemonAccount> = []) { (known, active, self.open) = (accounts, accounts.first, open) }
    func fails(_ fault: DaemonFault?) { self.fault = fault }
    func pluginFails(_ fault: DaemonFault?) { pluginFault = fault }
    func locksItself() { open = [] }
    func activates(_ a: DaemonAccount?) { active = a }
    func holds(_ op: String, _ opens: AsyncStream<Void>) { gate = (op, opens) }

    func ops() -> [String] { asked.compactMap { $0["op"].text } }
    func commands() -> [String] { ops().filter { !["status", "accounts", "plugins"].contains($0) } }

    func call(_ request: JSON) async throws -> JSON {
        asked.append(request)
        if let gate, gate.op == request["op"].text {
            self.gate = nil
            for await _ in gate.opens { break }
        }
        if let fault { throw fault }
        switch request["op"].text {
        case "status":
            guard let active else { return ["result": "status", "vault": ["state": "needs_setup"]] }
            return ["result": "status", "biometric": true, "pin": false,
                    "vault": ["state": open.contains(active) ? "unlocked" : "locked", "email": .string(active.email), "server": .string(active.server)]]
        case "accounts":
            return ["result": "accounts", "accounts": .array(known.map { ["account": ["id": .string($0.email), "email": .string($0.email), "base_url": .string($0.server)]] })]
        case "plugins":
            return ["result": "plugins", "plugins": [["id": "ssh", "enabled": true], ["id": "kube", "enabled": false]]]
        case "unlock", "biometric_unlock", "pin_unlock":
            if let password = request["password"].text, password != "right" { throw DaemonFault.refused(PluginRefusal("err.badPassword")) }
            open.insert(active!)
            return ["result": "vault"]
        case "lock":
            open.remove(active!)
            return ["result": "vault"]
        case "switch_account":
            active = known.first { $0.email == request["id"].text }
            return ["result": "vault"]
        case "take_notices":
            return ["result": "notices", "notices": [["title": "t", "body": "b"]]]
        case "plugin", "plugin_with_fields":
            if let pluginFault { throw pluginFault }
            return ["result": "plugin", "payload": ["got": request["payload"]]]
        default: return ["result": "done"]
        }
    }
}

@MainActor @Suite struct DaemonSessionTests {
    private func session(_ daemon: FakeDaemon, tauri: Bool = false) -> DaemonSession {
        DaemonSession(daemon: daemon, defaults: UserDefaults(suiteName: UUID().uuidString)!, otherAppRuns: { tauri })
    }

    @Test func accountsAreTheSameHoweverTheyAreWritten() {
        func a(_ e: String, _ s: String) -> DaemonAccount { DaemonAccount(email: e, server: s) }
        #expect(a(" Me@Example.test ", "https://Vault.Example.test:443/").isSame(as: me))
        #expect(a("me@x.y", "https://bitwarden.com").isSame(as: DaemonAccount(email: "me@x.y", server: .us)))
        #expect(a("me@x.y", "http://localhost:80").isSame(as: a("me@x.y", "http://localhost")))
        for different in [a("me@example.test", "https://vault.example.test/other"), a("me@example.test", "http://vault.example.test"),
                          a("me@example.test", "https://vault.example.test:8443"), a("you@example.test", me.server), a("me@example.test", "")] {
            #expect(!different.isSame(as: me), "\(different)")
        }
        #expect(!a("", me.server).isSame(as: a("", me.server)))
        #expect(!DaemonAccount(email: "me@x.y", server: .us).isSame(as: DaemonAccount(email: "me@x.y", server: .eu)))
    }

    @Test func theTypedPasswordOpensTheSameAccount() async {
        let daemon = FakeDaemon(me)
        let s = session(daemon)
        await s.appUnlocked(me, password: "right")
        #expect(s.state == .open && s.refusal == nil)
        #expect(s.plugins.map(\.id) == ["ssh", "kube"] && s.plugins[0].isOn && !s.plugins[1].isOn)
        #expect(await daemon.commands() == ["unlock"])
    }

    @Test func thePasswordStaysHomeWhenItShould() async {
        // The setting is off.
        var daemon = FakeDaemon(me)
        var s = session(daemon)
        s.unlocksTogether = false
        await s.appUnlocked(me, password: "right")
        #expect(s.state == .locked(touchID: true, pin: false))
        #expect(await daemon.commands() == [])
        // Another account, open or not.
        daemon = FakeDaemon(other, me)
        s = session(daemon)
        await s.appUnlocked(me, password: "right")
        #expect(s.state == .anotherAccount(app: me, daemon: other, canSwitch: true))
        #expect(await daemon.commands() == [])
        // Touch ID or a PIN: there is no password, and the daemon's own prompt waits for the button.
        daemon = FakeDaemon(me)
        s = session(daemon)
        await s.appUnlocked(me)
        #expect(await daemon.commands() == [])
        await s.unlockByTouchID()
        #expect(s.state == .open)
        #expect(await daemon.commands() == ["biometric_unlock"])
    }

    @Test func theChoiceNotToUnlockTogetherIsKept() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let s = DaemonSession(daemon: FakeDaemon(me), defaults: defaults, otherAppRuns: { false })
        #expect(s.unlocksTogether)
        s.unlocksTogether = false
        #expect(!DaemonSession(daemon: FakeDaemon(me), defaults: defaults, otherAppRuns: { false }).unlocksTogether)
    }

    @Test func aWrongPasswordIsSaidAndTheStateStands() async {
        let s = session(FakeDaemon(me))
        await s.appUnlocked(me, password: "wrong")
        #expect(s.state == .locked(touchID: true, pin: false))
        #expect(s.refusal == .key("err.badPassword"))
        await s.unlock(password: "right")
        #expect(s.state == .open && s.refusal == nil)
    }

    @Test func aButtonDrawnForOneAccountDoesNotOpenAnother() async {
        let daemon = FakeDaemon(me, other)
        let s = session(daemon)
        await s.appUnlocked(me)
        await daemon.activates(other)
        await s.unlock(password: "right")
        #expect(await daemon.commands() == [])
        #expect(s.state == .anotherAccount(app: me, daemon: other, canSwitch: true))
    }

    @Test func theAccountIsSwitchedOnThePressAlone() async {
        let daemon = FakeDaemon(other, me, open: [other])
        let s = session(daemon)
        await s.appUnlocked(me)
        await s.refresh()
        #expect(await daemon.commands() == [])
        await s.switchAccount()
        #expect(s.state == .locked(touchID: true, pin: false))
        #expect(await daemon.commands() == ["switch_account"])
        #expect(await daemon.active == me)
        let stranger = FakeDaemon(other)
        let t = session(stranger)
        await t.appUnlocked(me)
        #expect(t.state == .anotherAccount(app: me, daemon: other, canSwitch: false))
        await t.switchAccount()
        #expect(await stranger.commands() == [])
    }

    @Test(arguments: [(DaemonFault.absent, DaemonState.absent), (.tooOld, .tooOld), (.notTrusted, .notTrusted), (.timeout(sent: true), .failed(.key("err.daemonSilent")))])
    func aDaemonThatDoesNotAnswerIsAState(_ fault: DaemonFault, _ state: DaemonState) async {
        let daemon = FakeDaemon(me)
        await daemon.fails(fault)
        let s = session(daemon)
        await s.appUnlocked(me, password: "right")
        #expect(s.state == state)
        #expect(await daemon.ops() == ["status"])
        await daemon.fails(nil)
        await s.refresh()
        #expect(s.state == .locked(touchID: true, pin: false))
    }

    @Test func aDaemonWithNoAccountIsSignedOut() async {
        let s = session(FakeDaemon())
        await s.appUnlocked(me, password: "right")
        #expect(s.state == .signedOut)
    }

    @Test func lockingTheAppDropsTheScreensAndLeavesTheDaemonOpen() async throws {
        let daemon = FakeDaemon(me, open: [me])
        let s = session(daemon)
        await s.appUnlocked(me)
        let screens = try #require(s.screens(of: "ssh"))
        #expect(s.screens(of: "kube") == nil, "it is off")
        await s.appLocked()
        #expect(s.state == .unknown && s.plugins.isEmpty && s.screens(of: "ssh") == nil)
        #expect(await daemon.commands() == [])
        // A screen still held makes no link of its own any more.
        await #expect(throws: RoadFault.notSent(.key("err.vaultLocked"))) { try await screens.view("") }
        #expect(await daemon.commands() == [])
        await s.refresh()
        s.userIsActive()
        #expect(await daemon.commands() == [])

        await s.appUnlocked(me)
        #expect(s.state == .open)
        await s.appLocked(daemonToo: true)
        #expect(await daemon.commands() == ["lock"])
    }

    @Test func aLockOfBothDuringAnUnlockComesAfterIt() async throws {
        let daemon = FakeDaemon(me)
        let (gate, opens) = AsyncStream<Void>.makeStream()
        await daemon.holds("unlock", gate)
        let s = session(daemon)
        let unlocking = Task { await s.appUnlocked(me, password: "right") }
        while await !daemon.ops().contains("unlock") { await Task.yield() }
        let locking = Task { await s.appLocked(daemonToo: true) }
        while s.account != nil { await Task.yield() }
        opens.yield()
        await unlocking.value
        await locking.value
        #expect(await daemon.commands() == ["unlock", "lock"])
        #expect(await daemon.open.isEmpty)
        #expect(s.state == .unknown && s.plugins.isEmpty)
    }

    @Test func aPasswordIsNotSentOnceTheAppIsLocked() async {
        let daemon = FakeDaemon(me)
        let (gate, opens) = AsyncStream<Void>.makeStream()
        await daemon.holds("status", gate)
        let s = session(daemon)
        let unlocking = Task { await s.appUnlocked(me, password: "right") }
        while await daemon.ops().isEmpty { await Task.yield() }
        await s.appLocked()
        opens.yield()
        await unlocking.value
        #expect(await daemon.commands() == [])
    }

    @Test func theScreensGoWhenTheDaemonLocksItself() async {
        let daemon = FakeDaemon(me, open: [me])
        let s = session(daemon)
        await s.appUnlocked(me)
        let before = s.screens(of: "ssh") as? SealedScreens
        #expect(before != nil && before === s.screens(of: "ssh") as? SealedScreens, "one link for all of a plugin's screens")
        await daemon.fails(.timeout(sent: true))
        await s.refresh()
        await daemon.fails(nil)
        await s.refresh()
        #expect(before === s.screens(of: "ssh") as? SealedScreens, "a slow answer is no lock")
        await daemon.locksItself()
        await s.refresh()
        #expect(s.screens(of: "ssh") == nil)
        await s.unlock(password: "right")
        #expect(s.screens(of: "ssh") as? SealedScreens !== before)
    }

    @Test func theTauriAppsNoticesAreLeftToIt() async {
        let daemon = FakeDaemon(me, open: [me])
        let beside = session(daemon, tauri: true)
        await beside.appUnlocked(me)
        #expect(await beside.takeNotices().isEmpty)
        #expect(await daemon.commands() == [])
        let alone = session(daemon)
        await alone.appUnlocked(me)
        #expect(await alone.takeNotices() == [DaemonNotice(title: "t", body: "b")])
    }

    @Test func activityIsSentOnceInAWhile() async throws {
        let daemon = FakeDaemon(me, open: [me])
        let s = session(daemon)
        await s.appUnlocked(me)
        for _ in 0..<5 { s.userIsActive() }
        while await daemon.commands().isEmpty { await Task.yield() }
        try await Task.sleep(for: .milliseconds(50))
        #expect(await daemon.commands() == ["active"])
    }

    @Test func thePluginRoadSaysWhatSurelyDidNotRun() async throws {
        let daemon = FakeDaemon(me)
        let road = DaemonRoad(plugin: "hashicorp", daemon: daemon)
        #expect(try await road.call("ui", ["a": 1], fill: nil) == ["got": ["a": 1]])
        _ = try await road.call("ui_unseal", ["b": 1], fill: ScreenFill(entryID: "e", fields: ["share"], into: "shares"))
        #expect(await daemon.asked == [
            ["op": "plugin", "plugin": "hashicorp", "action": "ui", "payload": ["a": 1]],
            ["op": "plugin_with_fields", "plugin": "hashicorp", "action": "ui_unseal", "payload": ["b": 1], "entry_id": "e", "fields": ["share"], "into": "shares"],
        ])
        for (fault, want) in [(DaemonFault.absent, RoadFault.notSent(.key("err.daemonAbsent"))), (.channel(sent: false), .notSent(.key("err.channelFailed"))),
                              (.channel(sent: true), .lost(.key("err.channelFailed"))), (.timeout(sent: true), .lost(.key("err.daemonSilent")))] {
            await daemon.pluginFails(fault)
            await #expect(throws: want) { try await road.call("ui", [:], fill: nil) }
        }
        await daemon.pluginFails(.refused(PluginRefusal("err.linkGone")))
        await #expect(throws: PluginRefusal("err.linkGone")) { try await road.call("ui", [:], fill: nil) }
    }

    /// The other Rust library in the same program answers as well: their symbols do not meet.
    @Test func bothRustLibrariesLiveInOneProgram() async {
        #expect(throws: (any Error).self) { try KdbxFile.open(data: Data("no".utf8), password: Data("x".utf8)) }
        // This program is not signed by keyward: whoever holds the socket, nothing is sent.
        setenv("KEYWARD_HOME", NSTemporaryDirectory() + UUID().uuidString, 1)
        await #expect(throws: DaemonFault.absent) { try await DaemonClient().call(["op": "ping"]) }
    }
}
#endif
