#if os(macOS)
import Foundation
import KeywardKit
import KeywardPlugins
import Observation

/// The session as the plugins' screens know it.
@MainActor public final class DaemonPlugins: PluginSource {
    /// So many times in a row the daemon may fail to answer before the open screens, a terminal among them, are taken away.
    nonisolated static let patience = 3

    private let session: DaemonSession
    private let every: Duration
    private var last: PluginsState?
    private var misses = 0

    public init(_ session: DaemonSession, every: Duration = .seconds(5)) { (self.session, self.every) = (session, every) }

    /// The daemon tells nobody of a lock or of a plugin installed in the other app, so it is asked for as long as somebody reads this.
    public var states: AsyncStream<PluginsState> {
        let (states, out) = AsyncStream.makeStream(of: PluginsState.self)
        (last, misses) = (nil, 0)
        let asking = Task { [weak self, session, every] in
            while !Task.isCancelled {
                await session.refresh()
                guard let self, !Task.isCancelled else { out.finish(); return }
                if case .failed = session.state { misses += 1 } else { misses = 0 }
                tell(out)
                try? await Task.sleep(for: every)
            }
        }
        out.onTermination = { _ in asking.cancel() }
        follow(out)
        return states
    }

    private func follow(_ out: AsyncStream<PluginsState>.Continuation) {
        withObservationTracking { _ = (session.state, session.plugins) } onChange: { [weak self] in Task { @MainActor in self?.follow(out) } }
        tell(out)
    }

    private func tell(_ out: AsyncStream<PluginsState>.Continuation) {
        let now = Self.state(session)
        if case .failed = now, case .ready = last, misses < Self.patience { return }
        guard now != last else { return }
        last = now
        out.yield(now)
    }

    static func state(_ session: DaemonSession) -> PluginsState {
        switch session.state {
        case .unknown: .unknown
        case .absent: .absent
        case .tooOld: .tooOld
        case .notTrusted: .notTrusted
        case .signedOut: .signedOut
        case .locked(let touchID, let pin): .locked(touchID: touchID, pin: pin)
        case .anotherAccount(let app, let daemon, let canSwitch): .otherAccount(daemon: daemon.address, app: app.address, canSwitch: canSwitch)
        case .failed(let why): .failed(why)
        case .open: .ready(session.plugins.map(PluginInfo.init))
        }
    }

    public func unlock(by means: PluginUnlock) async throws {
        let why = switch means {
        case .touchID: await session.unlockByTouchID()
        case .pin(let pin): await session.unlock(pin: pin)
        case .password(let password): await session.unlock(password: password)
        }
        try refused(why)
    }
    public func switchAccount() async throws { try refused(await session.switchAccount()) }
    public func enable(_ id: String, agreed: [PluginPermission]) async throws { try refused(await session.turnOn(id, agreed: agreed.map(\.rawValue))) }

    public func disable(_ id: String) async throws { try refused(await session.turnOff(id)) }

    public func screens(of id: String) async throws -> any PluginScreens {
        guard let screens = session.screens(of: id) else { throw PluginRefusal("err.pluginOff") }
        return screens
    }
    public func words(of id: String, language: String) async throws -> JSON { try await session.words(of: id, language: language) }

    private func refused(_ why: PluginText?) throws { if let why { throw PluginRefusal(why) } }
}

extension PluginInfo {
    /// Out of the daemon's card. It does not say which rights are new since the last consent.
    init(_ plugin: DaemonPlugin) {
        let card = plugin.card
        self.init(id: plugin.id, title: card["title"].text ?? plugin.id, icon: card["icon"].text ?? "", version: card["version"].text ?? "",
                  about: .key(card["description"].text ?? ""), permissions: plugin.permissions.map(PluginPermission.init(rawValue:)),
                  // A card that is silent about it is not taken for signed.
                  isUnverified: card["unverified"] != .bool(false), isEnabled: plugin.isOn, isRemovable: card["origin"].text == "external",
                  isFound: card["found"].flag, isOutdated: card["outdated"].flag)
    }
}

extension DaemonAccount {
    /// As a person tells two accounts apart: one address may be on two servers.
    var address: String {
        let place = server.replacing(/^https:\/\//, with: "")
        return "\(email) · \(place.hasSuffix("/") ? String(place.dropLast()) : place)"
    }
}
#endif
