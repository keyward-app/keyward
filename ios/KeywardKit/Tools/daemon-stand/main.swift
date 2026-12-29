#if os(macOS)
import AppKit
import Foundation
import KeywardDaemon
import KeywardKdbx
import KeywardKit
import KeywardPlugins

// The client of scripts/mac-daemon-stand.sh: the Swift side against a real daemon, with invented data. It never touches
// the user's own: without a KEYWARD_HOME of the stand's it does nothing.
setvbuf(stdout, nil, _IOLBF, 0)
let env = ProcessInfo.processInfo.environment
guard let home = env["KEYWARD_HOME"], FileManager.default.fileExists(atPath: home + "/this-is-the-stand") else {
    print("KEYWARD_HOME is not the stand's")
    exit(2)
}

var failures = 0
@MainActor func check(_ what: String, _ ok: Bool, _ got: @autoclosure () -> Any = "") {
    print(ok ? "ok    \(what)" : "FAIL  \(what): \(got())")
    if !ok { failures += 1 }
}
@MainActor func finish() -> Never {
    print(failures == 0 ? "PASS" : "FAILED \(failures)")
    exit(failures == 0 ? 0 : 1)
}

let client = DaemonClient()
func fault(_ request: JSON) async -> DaemonFault? {
    do { _ = try await client.call(request) } catch { return error as? DaemonFault }
    return nil
}

let mode = CommandLine.arguments.dropFirst().first ?? "all"
switch mode {
case "expect-not-trusted", "expect-too-old", "expect-absent":
    // One and the same build under another signature, or before another daemon.
    let want: DaemonFault = mode == "expect-absent" ? .absent : mode == "expect-too-old" ? .tooOld : .notTrusted
    for op in ["status", "items"] {
        let got = await fault(["op": .string(op)])
        check("\(op) ends as \(want)", got == want, got as Any)
    }
    let got = await fault(["op": "unlock", "password": .string(env["STAND_PASSWORD"] ?? "")])
    check("unlock ends as \(want)", got == want, got as Any)
    finish()
case "all": break
default: print("unknown mode \(mode)"); exit(2)
}

let password = env["STAND_PASSWORD"] ?? "", account = DaemonAccount(email: env["STAND_EMAIL"] ?? "", server: env["STAND_SERVER"] ?? "")

// The other Rust library in the same signed program.
check("the kdbx library answers in the same program", (try? KdbxFile.open(data: Data("no".utf8))) == nil)

let pong = try? await client.call(["op": "ping"])
check("ping", pong?["result"] == "pong", pong as Any)

let refused = DaemonFault.refused(PluginRefusal("err.peerMacNotAllowed"))
for request: JSON in [
    ["op": "items"], ["op": "item_detail", "entry_id": "stand-ssh"], ["op": "reveal_secret", "entry_id": "stand-ssh", "field": "password"],
    ["op": "copy_secret", "entry_id": "stand-ssh", "field": "password"], ["op": "trash_item", "entry_id": "stand-ssh"], ["op": "get_settings"],
    ["op": "export_vault", "master_password": .string(password), "format": "json"], ["op": "plugin_remove", "id": "ssh"], ["op": "shutdown"],
    ["op": "plugin", "plugin": "ssh", "action": "resolve", "payload": [:]],
    ["op": "plugin_with_fields", "plugin": "ssh", "action": "resolve", "payload": [:], "entry_id": "stand-ssh", "fields": ["kw-host"], "into": "x"],
] {
    let got = await fault(request)
    check("\(request["op"].text ?? "") \(request["action"].text ?? "") is refused", got == refused, got as Any)
}

let defaults = UserDefaults(suiteName: "app.keyward.mac.stand")!
defaults.removePersistentDomain(forName: "app.keyward.mac.stand")
let session = DaemonSession(daemon: client, defaults: defaults, otherAppRuns: { false })

let stranger = DaemonAccount(email: "somebody@else.test", server: account.server)
await session.appUnlocked(stranger, password: password)
check("another account is told, with both addresses", session.state == .anotherAccount(app: stranger, daemon: account, canSwitch: false), session.state)
await session.appLocked()

await session.appUnlocked(account)
if case .locked = session.state { check("locked before a password", true) } else { check("locked before a password", false, session.state) }
await session.unlock(password: "not the password")
check("a wrong password is refused", session.refusal != nil && session.state != .open, session.state)
await session.appLocked()
await session.appUnlocked(account, password: password)
check("the typed password opens the daemon", session.state == .open, (session.state, session.refusal as Any))
check("ssh is among the plugins and on", session.plugins.contains { $0.id == "ssh" && $0.isOn }, session.plugins)

guard let screens = session.screens(of: "ssh") else {
    check("the screens of ssh", false)
    finish()
}
do {
    let places = try await screens.places()
    print("      places: \(places.root.title), \(places.places.count) of them")
    check("the places come through the sealed link", places.places.contains { $0.id.contains("stand.example.test") }, places)
    let route = env["STAND_ROUTE"] ?? "hosts"
    let page = try await screens.view(route)
    check("a screen comes through the sealed link", String(reflecting: page).contains("stand.example.test"), page)
} catch { check("places and a screen", false, error) }
do {
    _ = try await screens.act("no_such_operation")
    check("an unknown action is refused", false)
} catch { check("an unknown action is refused inside the link", error is PluginRefusal, error) }

// A terminal's read waits in the plugin; keystrokes and the main thread do not wait for it.
if env["STAND_TERMINAL"] == "1" {
    do {
        let made = try await screens.act("session_new", payload: ["host": "127.0.0.1", "port": .int(Int64(env["STAND_DEAD_PORT"] ?? "1")!), "user": "nobody"])
        print("      session: \(made)")
    } catch { print("      session_new: \(error)") }
}

session.userIsActive()
_ = await session.takeNotices()

// The daemon is locked by somebody else: the link is gone, and a screen says so rather than wait.
await session.appLocked()
let status = try? await client.call(["op": "status"])
check("locking the app leaves the daemon open", status?["vault"]["state"] == "unlocked", status as Any)
do {
    _ = try await screens.places()
    check("a screen kept past the lock answers nothing", false)
} catch { check("a screen kept past the lock answers nothing", error as? RoadFault == .notSent(.key("err.vaultLocked")), error) }

await session.appUnlocked(account)
let again = session.screens(of: "ssh")
_ = try? await again?.places()
_ = try? await client.call(["op": "lock"])
_ = try? await client.call(["op": "unlock", "password": .string(password)])
do {
    let places = try await again?.places()
    check("a link forgotten at a lock is made anew", places != nil)
} catch { check("a link forgotten at a lock is made anew", false, error) }

await session.appLocked(daemonToo: true)
let locked = try? await client.call(["op": "status"])
check("the command for both locks the daemon", locked?["vault"]["state"] == "locked", locked as Any)
defaults.removePersistentDomain(forName: "app.keyward.mac.stand")
finish()
#endif
