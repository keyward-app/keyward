#if os(macOS)
import AppKit
import Foundation
import KeywardKit
import KeywardPlugins
import Observation

/// An account as both sides know it: the address and the server.
public struct DaemonAccount: Hashable, Sendable {
    public let email: String
    public let server: String

    public init(email: String, server: String) { (self.email, self.server) = (email, server) }
    public init(email: String, server: Server) { self.init(email: email, server: server.base.absoluteString) }

    /// The same person on the same server, however either side wrote it down.
    public func isSame(as other: DaemonAccount) -> Bool {
        guard let mine = Self.normal(server), let theirs = Self.normal(other.server) else { return false }
        let address = Self.normal(address: email)
        return !address.isEmpty && address == Self.normal(address: other.email) && mine == theirs
    }

    private static func normal(address: String) -> String {
        address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func normal(_ server: String) -> String? {
        var text = server.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "https://" + text }
        guard let url = URLComponents(string: text), let scheme = url.scheme?.lowercased(), var host = url.host?.lowercased(), !host.isEmpty else { return nil }
        if ["bitwarden.com", "bitwarden.eu"].contains(host) { host = "vault." + host }
        let port = url.port ?? (scheme == "http" ? 80 : 443)
        var path = url.path
        while path.hasSuffix("/") { path.removeLast() }
        return "\(scheme)://\(host):\(port)\(path)"
    }
}

/// What the daemon is to the Mac app right now.
public enum DaemonState: Hashable, Sendable {
    /// Not asked yet.
    case unknown
    case absent, tooOld, notTrusted
    /// It has no account, is signed out of it, or its saved session does not read. Mended in the keyward app.
    case signedOut
    /// The app's own account; what it can be opened with besides the master password.
    case locked(touchID: Bool, pin: Bool)
    /// It works with another account. `canSwitch`: it knows the app's one too.
    case anotherAccount(app: DaemonAccount, daemon: DaemonAccount, canSwitch: Bool)
    case open
    /// It is there and did not answer as it should.
    case failed(PluginText)
}

public struct DaemonPlugin: Hashable, Sendable, Identifiable {
    public let id: String
    public let isOn: Bool
    /// The daemon's whole card: name, summary, icon, permissions, state.
    public let card: JSON
    public var permissions: [String] { card["permissions"].array.compactMap(\.text) }
}

public struct DaemonNotice: Hashable, Sendable { public let title: String, body: String }

/// The daemon beside the unlocked Mac app: what state it is in, its plugins and their screens. The app tells it when the
/// vault of its own is opened and locked, and calls `refresh` when its window comes to the front and every few seconds
/// while a plugin is on the screen: the daemon locks by its own clock and says so to nobody.
@MainActor @Observable public final class DaemonSession {
    /// Where the choice not to unlock both with one password is kept.
    public nonisolated static let unlocksTogetherKey = "daemon.unlocksTogether"
    /// The Tauri app reports activity no more often than this either.
    public nonisolated static let activityEvery = Duration.seconds(10)

    public private(set) var state = DaemonState.unknown
    public private(set) var plugins: [DaemonPlugin] = []
    /// Why the last command was not carried out, until the next one.
    public private(set) var refusal: PluginText?
    /// A master password typed in the app opens the daemon too, when it has the same account.
    public var unlocksTogether: Bool {
        didSet { defaults.set(unlocksTogether, forKey: Self.unlocksTogetherKey) }
    }
    /// The account open in the app; nil while the app is locked.
    public private(set) var account: DaemonAccount?

    @ObservationIgnored private let daemon: any DaemonCalling
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let otherAppRuns: @MainActor () -> Bool
    @ObservationIgnored private var roads: [String: (road: DaemonRoad, screens: SealedScreens)] = [:]
    @ObservationIgnored private var lastActive: ContinuousClock.Instant?
    /// The commands one after another: a lock asked for during an unlock comes after it.
    @ObservationIgnored private var last: Task<Void, Never>?

    public init(daemon: any DaemonCalling = DaemonClient(), defaults: UserDefaults = .standard,
                otherAppRuns: @escaping @MainActor () -> Bool = DaemonSession.tauriAppRuns) {
        (self.daemon, self.defaults, self.otherAppRuns) = (daemon, defaults, otherAppRuns)
        unlocksTogether = defaults.object(forKey: Self.unlocksTogetherKey) as? Bool ?? true
    }

    /// The Tauri app, by its bundle's identifier.
    public static func tauriAppRuns() -> Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: "me.loper").isEmpty }

    // MARK: The app's own vault

    /// The app was opened. `password`: the master password as typed, only when it was; after Touch ID or a PIN there is
    /// none, and `unlockByTouchID` is offered by a button.
    public func appUnlocked(_ account: DaemonAccount, password: String? = nil) async {
        if self.account != account {
            dropScreens()
            (plugins, state) = ([], .unknown)
        }
        self.account = account
        await inTurn { session in
            await session.look()
            guard let password, session.unlocksTogether, session.account == account, case .locked = session.state else { return }
            await session.command(["op": "unlock", "password": .string(password)])
        }
    }

    /// The app was locked: the screens and the keys of their links go. The daemon stays open, ssh works through it;
    /// `daemonToo` locks both.
    @discardableResult public func appLocked(daemonToo: Bool = false) async -> PluginText? {
        account = nil
        dropScreens()
        (plugins, state, refusal) = ([], .unknown, nil)
        guard daemonToo else { return nil }
        return await inTurn { session in
            do { _ = try await session.daemon.call(["op": "lock"]) } catch { return error.daemonText }
            return nil
        }
    }

    // MARK: Commands, each on the user's press

    /// The daemon's own prompt, for the password it keeps under Touch ID.
    @discardableResult public func unlockByTouchID() async -> PluginText? { await unlock(["op": "biometric_unlock"]) }
    @discardableResult public func unlock(pin: String) async -> PluginText? { await unlock(["op": "pin_unlock", "pin": .string(pin)]) }
    /// The master password typed for the daemon alone.
    @discardableResult public func unlock(password: String) async -> PluginText? { await unlock(["op": "unlock", "password": .string(password)]) }

    /// Makes the app's account the daemon's active one, for the Tauri app as well.
    @discardableResult public func switchAccount() async -> PluginText? {
        await inTurn { session in
            await session.look()
            guard case .anotherAccount = session.state, let id = await session.idOfOwnAccount() else { return nil }
            session.dropScreens()
            return await session.command(["op": "switch_account", "id": .string(id)])
        }
    }

    /// Switching a plugin on is consent to its permissions: the daemon asks for the finger, each time. `agreed`: those the
    /// person was shown. Compared before the finger here and after it by the daemon: nothing is turned on that asks for others.
    @discardableResult public func turnOn(_ id: String, agreed: [String]) async -> PluginText? {
        await inTurn { session in
            await session.look()
            guard session.state == .open else { return .key("err.vaultLocked") }
            guard let now = session.plugins.first(where: { $0.id == id }) else { return .key("err.noSuchPlugin", args: ["plugin": .string(id)]) }
            guard Set(now.permissions) == Set(agreed) else { return .key("err.pluginAsksForOther", args: ["plugin": .string(id)]) }
            return await session.command(["op": "plugin_enable", "id": .string(id), "on": true, "agreed": .array(agreed.map(JSON.string))])
        }
    }

    @discardableResult public func turnOff(_ id: String) async -> PluginText? {
        // Its screens go once the daemon says it is off: after a refused finger the plugin is still on, and so are they.
        await inTurn { await $0.command(["op": "plugin_enable", "id": .string(id), "on": false]) }
    }

    // MARK: Reading

    /// Asks the daemon how it is. Does not hold its vault open.
    public func refresh() async {
        guard account != nil else { return }
        await inTurn { await $0.look() }
    }

    /// The person did something in the window: keeps the daemon from locking by its clock. Call it on every key, press
    /// and scroll; it is sent every ten seconds at most, and only while the daemon is open.
    public func userIsActive() {
        guard account != nil, state == .open else { return }
        let now = ContinuousClock.now
        if let lastActive, now - lastActive < Self.activityEvery { return }
        lastActive = now
        Task { [daemon] in _ = try? await daemon.call(["op": "active"]) }
    }

    /// The plugins' messages. Reading empties a queue the Tauri app reads too, so while that app runs they are left to it.
    public func takeNotices() async -> [DaemonNotice] {
        guard account != nil, state == .open, !otherAppRuns(), let answer = try? await daemon.call(["op": "take_notices"]) else { return [] }
        return answer["notices"].array.map { DaemonNotice(title: $0["title"].text ?? "", body: $0["body"].text ?? "") }
    }

    /// A plugin's screens, while the app and the daemon are open and the plugin is on. The same ones until then: one link
    /// serves them all. After a lock ask for them anew; the old ones answer nothing.
    public func screens(of plugin: String) -> (any PluginScreens)? {
        guard account != nil, state == .open, plugins.contains(where: { $0.id == plugin && $0.isOn }) else { return nil }
        if let had = roads[plugin] { return had.screens }
        let road = DaemonRoad(plugin: plugin, daemon: daemon) { [weak self] in Task { await self?.refresh() } }
        let screens = SealedScreens(road: road)
        roads[plugin] = (road, screens)
        return screens
    }

    /// The words of a plugin's screens, or with an empty id the daemon's own.
    public func words(of plugin: String, language: String) async throws -> JSON {
        let words = try await daemon.call(["op": "plugin_words", "id": .string(plugin), "lang": .string(language)])["words"]
        guard words.isObject else { throw DaemonFault.unreadable }
        return words
    }

    // MARK: Inside

    @discardableResult private func inTurn<T: Sendable>(_ work: @escaping @MainActor (DaemonSession) async -> T?) async -> T? {
        let before = last
        let task = Task { @MainActor [weak self] () -> T? in
            await before?.value
            guard let self else { return nil }
            return await work(self)
        }
        last = Task { _ = await task.value }
        return await task.value
    }

    private func unlock(_ request: JSON) async -> PluginText? {
        await inTurn { session in
            // Looked at again: it may have been given another account since the button was drawn.
            await session.look()
            guard case .locked = session.state else { return nil }
            return await session.command(request)
        }
    }

    /// Carries a command out and looks at what became of the daemon.
    @discardableResult private func command(_ request: JSON) async -> PluginText? {
        guard account != nil else { return nil }
        var refused: PluginText?
        do { _ = try await daemon.call(request) } catch { refused = error.daemonText }
        await look()
        refusal = refused
        return refused
    }

    private func look() async {
        guard let account else { return }
        refusal = nil
        var (seen, cards) = (DaemonState.unknown, [DaemonPlugin]())
        do {
            seen = try await read(account)
            if seen == .open {
                cards = try await daemon.call(["op": "plugins"])["plugins"].array.compactMap { card in
                    card["id"].text.map { DaemonPlugin(id: $0, isOn: card["enabled"].flag, card: card) }
                }
            }
        } catch {
            seen = switch error as? DaemonFault {
            case .absent: .absent
            case .tooOld: .tooOld
            case .notTrusted: .notTrusted
            case .refused(let why) where why.code == "err.peerNotKeyward": .notTrusted
            default: .failed(error.daemonText)
            }
        }
        // Locked, or opened with another account, while the daemon was answering.
        guard self.account == account else { return }
        // A daemon that is only slow to answer keeps its links.
        if case .failed = seen {} else if seen != .open { dropScreens() }
        if seen == .open { for id in roads.keys where !cards.contains(where: { $0.id == id && $0.isOn }) { drop(id) } }
        if state != seen { state = seen }
        if plugins != cards { plugins = cards }
    }

    private func read(_ account: DaemonAccount) async throws -> DaemonState {
        let status = try await daemon.call(["op": "status"])
        let vault = status["vault"]
        guard let name = vault["state"].text else { throw DaemonFault.unreadable }
        guard ["locked", "unlocked"].contains(name) else { return .signedOut }
        let theirs = DaemonAccount(email: vault["email"].text ?? "", server: vault["server"].text ?? "")
        guard theirs.isSame(as: account) else {
            return .anotherAccount(app: account, daemon: theirs, canSwitch: await idOfOwnAccount() != nil)
        }
        return name == "unlocked" ? .open : .locked(touchID: status["biometric"].flag, pin: status["pin"].flag)
    }

    private func idOfOwnAccount() async -> String? {
        guard let account, let answer = try? await daemon.call(["op": "accounts"]) else { return nil }
        return answer["accounts"].array.map { $0["account"] }
            .first { DaemonAccount(email: $0["email"].text ?? "", server: $0["base_url"].text ?? "").isSame(as: account) }?["id"].text
    }

    private func dropScreens() { for id in roads.keys { drop(id) } }
    private func drop(_ plugin: String) {
        guard let had = roads.removeValue(forKey: plugin) else { return }
        had.road.shut()
        Task { await had.screens.close() }
    }
}

private extension Error {
    var daemonText: PluginText { (self as? DaemonFault)?.text ?? .raw(localizedDescription) }
}
#endif
