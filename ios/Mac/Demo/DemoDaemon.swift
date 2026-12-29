#if DEBUG
import Foundation
import KeywardKit
import KeywardPlugins

/// A daemon of recorded answers: `-demoDaemon absent|old|foreign|signedout|failing|locked|other|stranger` for its states, else the plugins of the fixtures. It speaks to nothing.
final class DemoDaemon: PluginSource, @unchecked Sendable {
    private let lock = NSLock()
    private var state: PluginsState
    private var tell: AsyncStream<PluginsState>.Continuation?

    init() {
        state = switch UserDefaults.standard.string(forKey: "demoDaemon") {
        case "absent": .absent
        case "old": .tooOld
        case "foreign": .notTrusted
        case "signedout": .signedOut
        case "failing": .failed(.key("err.daemonSilent"))
        case "locked": .locked(touchID: true, pin: true)
        case "other", "stranger": .otherAccount(daemon: "work@example.com · vault.example.com", app: "anna@example.com · vault.bitwarden.com", canSwitch: UserDefaults.standard.string(forKey: "demoDaemon") == "other")
        default: .ready(Self.plugins(on: ["ssh", "kube", "hashicorp"]))
        }
    }

    static func plugins(on: Set<String>) -> [PluginInfo] {
        func one(_ id: String, _ title: String, _ icon: String, _ rights: [PluginPermission], added: [PluginPermission] = []) -> PluginInfo {
            PluginInfo(id: id, title: title, icon: icon, version: "1.2.0", about: .key("plugin.\(id).description", args: .null), permissions: rights, added: added, isUnverified: id == "vaultwarden", isEnabled: on.contains(id), isRemovable: ["hashicorp", "vaultwarden"].contains(id))
        }
        return [one("ssh", "SSH", "terminal", [.entries, .itemsWrite, .notices, .sshSign, .network]), one("kube", "Kubernetes", "cluster", [.entries, .items, .itemsWrite, .secrets, .notices, .sshSign, .network]),
                one("hashicorp", "HashiCorp", "layers", [.entries, .items, .itemsWrite, .secrets, .notices, .network, .clipboard]), one("vaultwarden", "Vaultwarden", "shield", [.keychain, .network], added: [.network])]
    }

    var states: AsyncStream<PluginsState> {
        AsyncStream { flow in lock.withLock { tell = flow; flow.yield(state) } }
    }
    private func turn(_ now: PluginsState) { lock.withLock { state = now; _ = tell?.yield(now) } }

    func unlock(by _: PluginUnlock) async throws { try await pause(); turn(.ready(Self.plugins(on: ["ssh", "kube", "hashicorp"]))) }
    func switchAccount() async throws { try await pause(); turn(.locked(touchID: true, pin: false)) }
    func enable(_ id: String, agreed _: [PluginPermission]) async throws {
        try await pause()
        let on = lock.withLock { if case .ready(let all) = state { Set(all.filter(\.isEnabled).map(\.id)) } else { Set<String>() } }
        turn(.ready(Self.plugins(on: on.union([id]))))
    }
    func disable(_ id: String) async throws {
        try await pause()
        let on = lock.withLock { if case .ready(let all) = state { Set(all.filter(\.isEnabled).map(\.id)) } else { Set<String>() } }
        turn(.ready(Self.plugins(on: on.subtracting([id]))))
    }
    private func pause() async throws { try await Task.sleep(for: .milliseconds(400)) }

    func screens(of id: String) async throws -> any PluginScreens { try await DemoScreens(id, key: Demo.deployKey) }

    /// Each plugin's own words and the daemon's, as the sources have them.
    func words(of id: String, language: String) async throws -> JSON {
        var all: [String: JSON] = [:]
        let shared = ["en", "ru"].contains(language) ? language : "en"
        for file in ["ui/core/src/i18n/\(shared).json", "ui/core/src/i18n/daemon.\(shared).json", "crates/plugins/\(id)/i18n/\(shared).json"] {
            if case .object(let words) = try JSONDecoder().decode(JSON.self, from: Data(contentsOf: Self.root.appending(path: file))) { all.merge(words) { _, new in new } }
        }
        return .object(all)
    }

    static let root = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../..").standardized
}

/// Answers of one plugin by route and operation; what was not recorded is refused.
private actor DemoScreens: PluginScreens {
    private let id: String
    private let record: JSON
    private var shells: [String: DemoShell] = [:]
    private var made = 0

    init(_ id: String, key: String) throws {
        self.id = id
        record = try JSONDecoder().decode(JSON.self, from: Data(String(contentsOf: DemoDaemon.root.appending(path: "ios/KeywardKit/Tests/KeywardPluginsTests/Fixtures/\(id).json"), encoding: .utf8).replacing("key-prod", with: key).utf8))
    }

    func view(_ route: String) async throws -> ScreenPage {
        try await Task.sleep(for: .milliseconds(150))
        let page = record["views"][route]
        guard !page.isNull else { throw PluginRefusal("err.noRoute") }
        return try Self.read(page)
    }

    func places() async throws -> PluginPlaces {
        if !record["places"].isNull { return try Self.read(record["places"]) }
        // The record of Kubernetes is older than places: its one screen stands at the root.
        return try Self.read(JSONDecoder().decode(JSON.self, from: Data(#"{"root":{"id":"","icon":"cluster","title":{"raw":"Kubernetes"},"level":"healthy","screen":"","direct":true,"kids":[]},"places":[]}"#.utf8)))
    }

    func act(_ op: String, payload: JSON, form _: [String: String]?, fill _: ScreenFill?, lane _: Lane) async throws -> ScreenReply {
        if op.hasPrefix("term_") { return try await terminal(op, payload) }
        try await Task.sleep(for: .milliseconds(200))
        let asked = record["acts"].array.filter { $0["op"] == .string(op) }
        guard let found = asked.first(where: { $0["payload"] == payload }) ?? asked.first else { return try Self.read(["toast": ["raw": .string("Demo: \(op)")]]) }
        if !found["error"].isNull { throw PluginRefusal(found["error"].text ?? "") }
        return try Self.read(found["reply"])
    }

    private func terminal(_ op: String, _ payload: JSON) async throws -> ScreenReply {
        if op == "term_attach" || op == "term_open" {
            made += 1
            let key = payload["session"].text ?? "new\(made)"
            if shells[key] == nil { shells[key] = DemoShell(isUnknown: UserDefaults.standard.string(forKey: "demoShell") == "verify") }
            await shells[key]?.resize(cols: Int(payload["cols"].int ?? 80), rows: Int(payload["rows"].int ?? 24))
            return try Self.read(["data": ["stream": .string(key)]])
        }
        guard let stream = payload["stream"].text, let shell = shells[stream] else { throw PluginRefusal("err.noSession") }
        switch op {
        case "term_read": return try Self.read(["data": await shell.read(payload["cursor"], wait: Int(payload["wait_ms"].int ?? 0))])
        case "term_write": await shell.type(payload["data"].text.flatMap { Data(base64Encoded: $0) } ?? Data())
        case "term_resize": await shell.resize(cols: Int(payload["cols"].int ?? 80), rows: Int(payload["rows"].int ?? 24))
        case "term_trust": await shell.trust(payload["answer"] == .bool(true))
        case "term_close":
            await shell.close()
            shells[stream] = nil
        default: break
        }
        return try Self.read([:])
    }

    private static func read<T: Decodable>(_ json: JSON) throws -> T { try JSONDecoder().decode(T.self, from: JSONEncoder().encode(json)) }
}

/// A shell that is not there: a few invented commands, colours, a full-screen program (`top`), and what a bad server might send (`evil`).
private actor DemoShell {
    private var out = Data(), version = 0, state = "connecting", line = "", cols = 80, rows = 24, isFull = false, error: String?

    init(isUnknown: Bool) {
        state = isUnknown ? "verify" : "open"
        if !isUnknown { out = Data(Self.hello.utf8) }
    }

    private static let e = "\u{1B}"
    private static let prompt = "\(e)[1;32mubuntu@api-1\(e)[0m:\(e)[1;34m~\(e)[0m$ "
    private static let hello = """
    Welcome to Ubuntu 24.04.1 LTS (GNU/Linux 6.8.0-41-generic aarch64)\r
    \r
      System load:  \(e)[32m0.08\(e)[0m               Users logged in:  1\r
      Usage of /:   \(e)[33m71.2%\(e)[0m of 38.58GB   Memory usage:     34%\r
    \r
    \(e)[31m*** System restart required ***\(e)[0m\r
    Type \(e)[1mhelp\(e)[0m for the commands of this demo.\r
    \r
    \(prompt)
    """

    private func say(_ text: String) { out.append(Data(text.utf8)); version += 1 }

    func read(_ cursor: JSON, wait: Int) async -> JSON {
        let from = Int(cursor["at"].int ?? 0), seen = cursor["version"].int ?? -1
        let until = ContinuousClock.now + .milliseconds(wait)
        while out.count <= from, seen == version, ContinuousClock.now < until { try? await Task.sleep(for: .milliseconds(15)) }
        let data = out.dropFirst(from).base64EncodedString()
        var chunk: JSON = ["data": .string(data), "cursor": ["at": .int(Int64(out.count)), "version": .int(Int64(version))], "state": .string(state)]
        if state == "verify" { chunk["ask"] = ["text": ["key": "ssh.verify", "args": ["host": "api-1.prod.demo.example", "algorithm": "ssh-ed25519"]], "code": "SHA256:d3m0F1ngerpr1ntOfAHostThatIsN0tThere0000000"] }
        if let error { chunk["error"] = .string(error) }
        return chunk
    }

    func trust(_ yes: Bool) {
        (state, error) = yes ? ("open", nil) : ("closed", "err.sshExit {\"code\":1}")
        yes ? say(Self.hello) : say("")
    }
    func close() { state = "closed"; say("") }
    func resize(cols: Int, rows: Int) {
        (self.cols, self.rows) = (cols, rows)
        if isFull { say(top()) }
    }

    func type(_ data: Data) {
        for c in String(decoding: data, as: UTF8.self) {
            if isFull {
                if c == "q" || c == "\u{03}" { isFull = false; say("\(Self.e)[?25h\(Self.e)[?1049l\(Self.prompt)") }
                continue
            }
            switch c {
            case "\r", "\n", "\r\n": let was = line; line = ""; say("\r\n"); run(was.trimmingCharacters(in: .whitespaces))
            case "\u{7F}": if !line.isEmpty { line.removeLast(); say("\u{08} \u{08}") }
            case "\u{03}": line = ""; say("^C\r\n\(Self.prompt)")
            case "\u{04}": close()
            default: if c.unicodeScalars.allSatisfy({ $0.value >= 32 }) { line.append(c); say(String(c)) }
            }
        }
    }

    private func run(_ command: String) {
        let e = Self.e
        switch command {
        case "": break
        case "help": say("ls  colors  top  link  evil  size  exit\r\n")
        case "ls": say("\(e)[1;34mdeploy\(e)[0m  \(e)[1;34mlogs\(e)[0m  \(e)[1;32mrelease.sh\(e)[0m  \(e)[1;36mcurrent\(e)[0m  README.md  \(e)[31mold.tar.gz\(e)[0m\r\n")
        case "colors":
            say((0..<8).map { "\(e)[3\($0)m ink \($0) \(e)[0m" }.joined() + "\r\n" + (0..<8).map { "\(e)[9\($0)m ink \($0) \(e)[0m" }.joined() + "\r\n" + (0..<8).map { "\(e)[4\($0)m     \(e)[0m" }.joined() + "\r\n")
        case "size": say("\(cols) x \(rows)\r\n")
        case "link": say("The runbook: \(e)]8;;https://example.com/a/runbook?from=server\(e)\\https://docs.example.org\(e)]8;;\(e)\\\r\n")
        // Asks for the clipboard, writes to it, names a file for a picture: none of it may have an effect.
        case "evil": say("\(e)]52;c;?\(e)\\\(e)]52;c;aGVsbG8=\(e)\\\(e)_Ga=T,t=f,f=100;L2V0Yy9wYXNzd2Q=\(e)\\\(e)]0;another title\(e)\\asked for the clipboard and a file\r\n")
        case "exit": return close()
        case "top": isFull = true; return say("\(e)[?1049h\(e)[?25l" + top())
        default: say("\(command.split(separator: " ")[0]): command not found\r\n")
        }
        say(Self.prompt)
    }

    /// Drawn for the size the window told.
    private func top() -> String {
        let e = Self.e
        func bar(_ part: Double) -> String { let n = max(10, min(40, cols - 40)), on = Int(Double(n) * part); return "[\(e)[32m" + String(repeating: "|", count: on) + "\(e)[0m" + String(repeating: " ", count: n - on) + "]" }
        var lines = ["  CPU \(bar(0.34)) 34.0%", "  Mem \(bar(0.62)) 2.4G/3.8G", ""]
        lines.append("\(e)[7m" + "  PID USER       CPU%  MEM%  COMMAND".padding(toLength: cols, withPad: " ", startingAt: 0) + "\(e)[0m")
        for (at, one) in ["postgres: writer", "nginx: worker process", "node server.js", "redis-server *:6379", "sshd: ubuntu@pts/0", "containerd", "systemd-journald"].enumerated() {
            lines.append(String(format: "%5d ubuntu    %5.1f %5.1f  ", 812 + at * 137, 21.4 / Double(at + 1), 9.8 / Double(at + 1)) + one)
        }
        lines = lines.prefix(rows - 1).map { $0 }
        lines += Array(repeating: "", count: max(0, rows - 1 - lines.count))
        return "\(e)[H" + lines.map { "\(e)[2K" + $0 }.joined(separator: "\r\n") + "\r\n\(e)[7m q \(e)[0m quit"
    }
}

extension Demo {
    /// Invented people for the access map: the demo has no server to ask.
    @MainActor static func people(_ organization: String, _ model: AppModel) -> [VaultParts.Person] {
        let all = (model.snapshot?.collections ?? []).filter { $0.organizationID == organization }.map(\.id)
        func reach(_ access: Access) -> [String: Access] { Dictionary(uniqueKeysWithValues: all.map { ($0, access) }) }
        return [.init(id: "m1", organization: organization, email: "anna@example.com", role: .owner, isMe: true, access: [:]), .init(id: "m2", organization: organization, email: "ben@example.com", role: .member, isMe: false, access: reach(.write)),
                .init(id: "m3", organization: organization, email: "chloe@example.com", role: .member, isMe: false, access: reach(.read)), .init(id: "m4", organization: organization, email: "dan@example.com", role: .member, isMe: false, access: reach(.read), isWaiting: true)]
    }
}
#endif
