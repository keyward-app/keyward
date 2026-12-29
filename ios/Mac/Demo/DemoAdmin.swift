#if DEBUG
import Foundation
import KeywardDaemon
import KeywardKit
import KeywardPlugins

/// Answers of a daemon for the screens that change it. Nothing is installed, paired or asked of anybody.
actor DemoAdmin: DaemonCalling {
    private var sources = ["https://plugins.example.com/index.json", "https://team.example.org/keyward/index.json"]
    private var settings: [String: JSON] = ["ssh_outlives_lock": false, "lock_timeout": ["kind": "minutes", "minutes": 15], "clipboard_clear_seconds": 30]
    private var trusts = false
    private var paired: [JSON] = [["key": "a", "words": ["amber", "bridge", "copper", "delta", "ember"], "browser": "Google Chrome", "mac": "Anna’s Mac", "at": 1_790_000_000]]
    private var asking: [JSON] = [["key": "b", "words": ["lantern", "meadow", "north", "orbit", "pepper"], "browser": "Arc", "mac": "", "at": 1_798_000_000]]
    private static let words: JSON = ["river", "stone", "velvet", "window", "yellow"]

    func call(_ request: JSON) async throws -> JSON {
        try await Task.sleep(for: .milliseconds(200))
        switch request["op"].text {
        case "plugin_catalog": return ["result": "plugin_catalog", "entries": [
            offer("hashicorp", "HashiCorp", "layers", "1.3.0", installed: "1.2.0", trusted: true),
            offer("backup", "Backup", "database", "0.4.1", about: "Keeps an encrypted copy of the vault on your own disk", trusted: trusts),
            offer("tokens", "Tokens", "clock", "2.0.0", about: "Warns before access tokens run out", trusted: true),
        ]]
        case "plugin_look":
            let id = request["from"].text?.split(separator: "/").last.map(String.init) ?? "backup"
            return ["result": "plugin", "payload": ["id": .string(id), "title": .string(id.capitalized), "version": "1.3.0", "icon": "database", "description": "", "seen": "demo", "permissions": ["items", "notices", "network"],
                                                    "added_permissions": [], "installed_version": id == "hashicorp" ? "1.2.0" : "", "publisher": "example-team", "fingerprint": Self.words, "unverified": .bool(request["from"].text?.hasPrefix("/") == true)]]
        case "plugin_put": return ["result": "plugin", "payload": ["enabled": false]]
        case "plugin_trust": trusts = true
        case "plugin_sources":
            if case .array(let all) = request["set"] { sources = all.compactMap(\.text) }
            return ["result": "plugin_sources", "sources": .array(sources.map(JSON.string))]
        case "extensions": return ["result": "extensions", "paired": .array(paired), "pending": .array(asking)]
        case "extension_pair":
            paired += asking
            asking = []
        case "extension_unpair": paired.removeAll { $0["key"] == request["key"] }
        case "set_rule":
            let rule = request["rule"]
            settings[rule["name"] == "clipboard_clear" ? "clipboard_clear_seconds" : rule["name"].text ?? ""] = rule["value"]
            return ["result": "settings", "settings": .object(settings)]
        case "get_settings": return ["result": "settings", "settings": .object(settings)]
        default: break
        }
        return ["result": "done"]
    }

    private func offer(_ id: String, _ title: String, _ icon: String, _ version: String, about: String? = nil, installed: String? = nil, trusted: Bool) -> JSON {
        ["id": .string(id), "title": .string(title), "icon": .string(icon), "version": .string(version), "description": .string(about ?? "plugin.\(id).description"), "url": .string("https://plugins.example.com/\(id)"),
         "source": "https://plugins.example.com/index.json", "publisher": "example-team", "fingerprint": Self.words, "trusted": .bool(trusted), "signed": true, "installed": .bool(installed != nil), "installed_version": JSON(installed), "update": .bool(installed != nil)]
    }
}

/// `-demoService none|old|stopped|update|silent|newer|byHand|unfinished`: a Mac made of a folder in the temporary directory and a launchd that is a set.
final class DemoMac: ServiceSystem, @unchecked Sendable {
    private let lock = NSLock()
    private var jobs: Set<String> = [], isSilent = false, isByHand = false
    private var command = URL.temporaryDirectory

    static func service() -> ServiceInstaller {
        let root = URL.temporaryDirectory.appending(path: "keyward-demo-service"), files = FileManager.default, mac = DemoMac()
        try? files.removeItem(at: root)
        let home = root.appending(path: "home"), app = root.appending(path: "app"), bin = home.appending(path: ".local/bin"), stamp = root.appending(path: "service.json")
        for folder in [app, bin, home.appending(path: "Library/Application Support/Google/Chrome"), home.appending(path: "Library/Application Support/Arc/User Data")] { try? files.createDirectory(at: folder, withIntermediateDirectories: true) }
        func carry(_ build: String, _ at: Int) {
            for (file, name) in [("keyward", "me.loper.cli"), ("keyward-passkey-host", "me.loper.passkey-host")] { try? Data("\(name) \(build)".utf8).write(to: app.appending(path: file)) }
            try? Data("{\"version\":\"1.0.0\",\"at\":\(at),\"commit\":\"\(build)\"}".utf8).write(to: stamp)
        }
        carry("one", 2)
        mac.command = bin.appending(path: "keyward")
        let service = ServiceInstaller(places: ServicePlaces(home: home, carried: app, stamp: stamp), system: mac)
        switch UserDefaults.standard.string(forKey: "demoService") {
        case "none": break
        case "byHand": mac.isByHand = true
        case "old":
            try? Data("me.loper.cli old".utf8).write(to: mac.command)
            mac.jobs = [ServicePlaces.label]
        case let asked:
            try? service.install()
            if asked == "stopped" { mac.jobs = [] }
            if asked == "silent" { mac.isSilent = true }
            if asked == "update" { carry("two", 3) }
            if asked == "newer" { carry("zero", 1) }
            if asked == "unfinished" { try? Data(#"{"folder":"gone"}"#.utf8).write(to: home.appending(path: ".keyward/service/journal.json")) }
        }
        return service
    }

    func isLoaded(_ label: String) -> Bool { lock.withLock { jobs.contains(label) } }
    func load(_: URL, _ label: String) { lock.withLock { _ = jobs.insert(label) } }
    func unload(_ label: String) { lock.withLock { _ = jobs.remove(label) } }
    func answer(at _: URL) -> ServiceAnswer? {
        lock.withLock { isByHand || (!jobs.isEmpty && !isSilent) ? ServiceAnswer(pid: 4242, hash: try? Data(contentsOf: command), version: "1.0.0") : nil }
    }
    func wait(_: Duration) {}
    func identity(of program: URL) -> CodeIdentity? {
        guard let body = try? Data(contentsOf: program), let name = String(decoding: body, as: UTF8.self).split(separator: " ").first else { return nil }
        return CodeIdentity(identifier: String(name), hash: body, isOurs: true)
    }
}
#endif
