#if os(macOS)
import Foundation
import KeywardKit
import KeywardPlugins

/// A plugin of the showcase.
public struct PluginOffer: Hashable, Sendable, Identifiable {
    public let id: String, title: String, about: String, icon: String, url: String, version: String
    public let publisher: String, words: [String], source: String
    public let isTrusted: Bool, isSigned: Bool
    /// The installed version, whether it came from here or not.
    public let installed: String?
    public let isUpdate: Bool
    /// Why this version was withdrawn.
    public let withdrawn: String?
    /// Out of the cache: the source did not answer.
    public let isStale: Bool

    public init?(_ card: JSON) {
        guard let id = card["id"].text, let url = card["url"].text else { return nil }
        func text(_ key: String) -> String { card[key].text ?? "" }
        (self.id, self.url, title, about, icon) = (id, url, card["title"].text ?? id, text("description"), text("icon"))
        (version, publisher, source, words) = (text("version"), text("publisher"), text("source"), card["fingerprint"].array.compactMap(\.text))
        (isTrusted, isSigned, isStale) = (card["trusted"].flag, card["signed"].flag, card["stale"].flag)
        installed = card["installed"].flag ? text("installed_version") : nil
        (isUpdate, withdrawn) = (card["update"].flag, card["revoked"].flag ? text("reason") : nil)
    }
}

/// A package the daemon has taken in and not installed: what a person agrees to.
public struct PluginLook: Hashable, Sendable, Identifiable {
    /// The mark of these very bytes. Installing goes by it and by nothing else.
    public let seen: String
    public let plugin: PluginInfo
    public let publisher: String, words: [String], installed: String?
    /// It takes the place of a plugin of another publisher, or of one that nobody signed.
    public let replaces: Bool
    public var id: String { seen }

    public init?(_ card: JSON) {
        guard let seen = card["seen"].text, let id = card["id"].text else { return nil }
        self.seen = seen
        func rights(_ key: String) -> [PluginPermission] { card[key].array.compactMap(\.text).map(PluginPermission.init(rawValue:)) }
        plugin = PluginInfo(id: id, title: card["title"].text ?? id, icon: card["icon"].text ?? "", version: card["version"].text ?? "", about: .key(card["description"].text ?? ""),
                            permissions: rights("permissions"), added: rights("added_permissions"), isUnverified: card["unverified"] != .bool(false), isEnabled: false)
        (publisher, words) = (card["publisher"].text ?? "", card["fingerprint"].array.compactMap(\.text))
        replaces = card["replaces"].flag
        installed = card["installed_version"].text.flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// A browser's extension: paired, or asking for it.
public struct BrowserPairing: Hashable, Sendable, Identifiable {
    public let key: String, words: [String], browser: String, mac: String
    public let at: Date?
    public var id: String { key }

    public init?(_ row: JSON) {
        guard let key = row["key"].text else { return nil }
        (self.key, words, browser, mac) = (key, row["words"].array.compactMap(\.text), row["browser"].text ?? "", row["mac"].text ?? "")
        at = row["at"].int.flatMap { $0 > 0 ? Date(timeIntervalSince1970: Double($0)) : nil }
    }
}

/// When the daemon locks by itself.
public enum DaemonLock: Hashable, Sendable {
    case minutes(Int), onRestart, never

    init?(_ json: JSON) {
        switch json["kind"].text {
        case "minutes": self = .minutes(json["minutes"].int ?? 0)
        case "on_restart": self = .onRestart
        case "never": self = .never
        default: return nil
        }
    }
    var json: JSON {
        switch self {
        case .minutes(let n): ["kind": "minutes", "minutes": .int(Int64(n))]
        case .onRestart: ["kind": "on_restart"]
        case .never: ["kind": "never"]
        }
    }
}

/// The rules the daemon keeps for itself, whatever this app's own are.
public struct DaemonRules: Hashable, Sendable {
    public let sshOutlivesLock: Bool, lock: DaemonLock, clipboardSeconds: Int

    init?(_ settings: JSON) {
        guard let lock = DaemonLock(settings["lock_timeout"]) else { return nil }
        (sshOutlivesLock, self.lock, clipboardSeconds) = (settings["ssh_outlives_lock"].flag, lock, settings["clipboard_clear_seconds"].int ?? 0)
    }
}

public enum DaemonRule: Sendable {
    case sshOutlivesLock(Bool), lock(DaemonLock), clipboardSeconds(Int)

    var json: JSON {
        switch self {
        case .sshOutlivesLock(let on): ["name": "ssh_outlives_lock", "value": .bool(on)]
        case .lock(let lock): ["name": "lock_timeout", "value": lock.json]
        case .clipboardSeconds(let n): ["name": "clipboard_clear", "value": .int(Int64(n))]
        }
    }
}

/// What the daemon lets this app change. Each call throws `DaemonFault`; where a finger is needed the daemon asks for it
/// itself and says in its own prompt what for.
public struct DaemonAdmin: Sendable {
    private let daemon: any DaemonCalling
    public init(_ daemon: any DaemonCalling = DaemonClient()) { self.daemon = daemon }

    // MARK: Plugins

    public func offers(refresh: Bool) async throws -> [PluginOffer] {
        try list(await daemon.call(["op": "plugin_catalog", "refresh": .bool(refresh)]), "entries").compactMap(PluginOffer.init)
    }
    /// Takes the package in to be shown. `from`: an address of the showcase, or a path.
    public func look(at from: String) async throws -> PluginLook {
        guard let look = PluginLook(try await daemon.call(["op": "plugin_look", "from": .string(from)])["payload"]) else { throw DaemonFault.unreadable }
        return look
    }
    /// Installs what was shown, or nothing. Whether it is on by now: an update that asks for no more than before stays on.
    @discardableResult public func install(_ look: PluginLook) async throws -> Bool {
        try await daemon.call(["op": "plugin_put", "seen": .string(look.seen)])["payload"]["enabled"].flag
    }
    public func remove(_ id: String) async throws { _ = try await daemon.call(["op": "plugin_remove", "id": .string(id)]) }

    /// `words`: those the person has compared.
    public func trust(_ publisher: String, words: [String]) async throws {
        _ = try await daemon.call(["op": "plugin_trust", "publisher": .string(publisher), "trust": true, "words": .array(words.map(JSON.string))])
    }
    /// Turns the publisher's plugins off as well.
    public func distrust(_ publisher: String) async throws { _ = try await daemon.call(["op": "plugin_trust", "publisher": .string(publisher), "trust": false]) }

    public func sources() async throws -> [String] { try addresses(await daemon.call(["op": "plugin_sources", "set": nil])) }
    /// `was`: the list as it was shown. One address more or less at a time, for the prompt names it.
    public func setSources(_ all: [String], was: [String]) async throws -> [String] {
        try addresses(await daemon.call(["op": "plugin_sources", "set": .array(all.map(JSON.string)), "was": .array(was.map(JSON.string))]))
    }

    // MARK: Browsers

    public func browsers() async throws -> (paired: [BrowserPairing], asking: [BrowserPairing]) {
        let answer = try await daemon.call(["op": "extensions"])
        return (try list(answer, "paired").compactMap(BrowserPairing.init), try list(answer, "pending").compactMap(BrowserPairing.init))
    }
    public func pair(_ browser: BrowserPairing) async throws { _ = try await daemon.call(["op": "extension_pair", "key": .string(browser.key)]) }
    public func unpair(_ browser: BrowserPairing) async throws { _ = try await daemon.call(["op": "extension_unpair", "key": .string(browser.key)]) }

    // MARK: Rules

    public func rules() async throws -> DaemonRules { try rules(in: await daemon.call(["op": "get_settings"])) }
    public func set(_ rule: DaemonRule) async throws -> DaemonRules { try rules(in: await daemon.call(["op": "set_rule", "rule": rule.json])) }

    private func rules(in answer: JSON) throws -> DaemonRules {
        guard let rules = DaemonRules(answer["settings"]) else { throw DaemonFault.unreadable }
        return rules
    }
    private func list(_ answer: JSON, _ key: String) throws -> [JSON] {
        guard case .array(let all) = answer[key] else { throw DaemonFault.unreadable }
        return all
    }
    private func addresses(_ answer: JSON) throws -> [String] { try list(answer, "sources").compactMap(\.text) }
}
#endif
