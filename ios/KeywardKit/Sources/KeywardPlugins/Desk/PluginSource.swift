import KeywardKit

/// A right a plugin asks for. One this app has no words for is shown by its name and never left out.
public struct PluginPermission: OpenWord {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let entries = PluginPermission(rawValue: "entries"), items = PluginPermission(rawValue: "items"), itemsWrite = PluginPermission(rawValue: "items_write"),
        notices = PluginPermission(rawValue: "notices"), clipboard = PluginPermission(rawValue: "clipboard"), sshSign = PluginPermission(rawValue: "ssh_sign"),
        secrets = PluginPermission(rawValue: "secrets"), keychain = PluginPermission(rawValue: "keychain"), network = PluginPermission(rawValue: "network")

    /// Together with the network these could carry secrets away.
    public static func weighty(in all: [PluginPermission]) -> [PluginPermission] { all.contains(.network) ? all.filter { $0 == .secrets } : [] }
}

/// A plugin as the daemon lists it.
public struct PluginInfo: Hashable, Sendable, Identifiable {
    public let id: String, title: String, icon: String, version: String, about: PluginText
    public let permissions: [PluginPermission]
    /// Those an update asks for over what was agreed to.
    public let added: [PluginPermission]
    /// The package carries no signature.
    public let isUnverified: Bool
    public let isEnabled: Bool
    /// Installed by a person; the others are part of the service.
    public let isRemovable: Bool
    /// It lies in the plugins folder and nobody installed it: off until a person agrees.
    public let isFound: Bool
    /// Too old for the service to give it values out of the vault.
    public let isOutdated: Bool

    public init(id: String, title: String, icon: String, version: String, about: PluginText, permissions: [PluginPermission], added: [PluginPermission] = [], isUnverified: Bool = false, isEnabled: Bool, isRemovable: Bool = false, isFound: Bool = false, isOutdated: Bool = false) {
        (self.id, self.title, self.icon, self.version, self.about) = (id, title, icon, version, about)
        (self.permissions, self.added, self.isUnverified, self.isEnabled, self.isRemovable) = (permissions, added, isUnverified, isEnabled, isRemovable)
        (self.isFound, self.isOutdated) = (isFound, isOutdated)
    }
}

/// How this app stands with the daemon that runs the plugins.
public enum PluginsState: Hashable, Sendable {
    /// Not asked yet: nothing is said of it.
    case unknown
    /// No daemon on this Mac: plugins are not spoken of, but for a line in the settings.
    case absent
    /// It does not know the plugins' screens yet.
    case tooOld
    /// It is there, and one of the two does not take the other's signature for its own.
    case notTrusted
    /// It has no account open to anybody: signed in to in the keyward app.
    case signedOut
    /// With the account of this app. What opens it besides the master password.
    case locked(touchID: Bool, pin: Bool)
    /// It has the vault of another account open. `canSwitch`: it knows this app's one too.
    case otherAccount(daemon: String, app: String, canSwitch: Bool)
    /// It is there and does not answer as it should.
    case failed(PluginText)
    case ready([PluginInfo])

    /// The states between which a refusal of the last command still stands.
    func isLike(_ other: PluginsState) -> Bool {
        switch (self, other) {
        case (.ready, .ready), (.locked, .locked), (.otherAccount, .otherAccount): true
        default: self == other
        }
    }
}

/// By what the daemon is opened. It checks it itself; nothing of it is kept here.
public enum PluginUnlock: Sendable { case touchID, pin(String), password(String) }

/// What this app says itself, for a daemon that is silent cannot: the app has the words of each.
public enum AppWord: String, CaseIterable, Sendable {
    case daemonAbsent = "err.daemonAbsent", daemonNotOurs = "err.daemonNotOurs", daemonTooOld = "err.daemonTooOld", daemonSilent = "err.daemonSilent",
        channelFailed = "err.channelFailed", answerUnreadable = "err.answerUnreadable", actionUncertain = "err.actionUncertain", vaultLocked = "err.vaultLocked", pluginOff = "err.pluginOff"
}

/// The daemon as the screens see it. `DaemonSession` in the app, recorded answers in the demo.
///
/// `states` gives the state now and then every change of it, and serves one reader. What `unlock`, `switchAccount` and `enable` lead to comes
/// there too: the calls themselves only say that they were carried out, or throw a `PluginRefusal`.
public protocol PluginSource: Sendable {
    var states: AsyncStream<PluginsState> { get async }
    func unlock(by: PluginUnlock) async throws
    /// Turns the daemon to the account that is open here.
    func switchAccount() async throws
    /// `agreed`: the rights the person was shown. The daemon refuses when the plugin asks for others by now.
    func enable(_ id: String, agreed: [PluginPermission]) async throws
    /// For the whole daemon, so for the other keyward app too. Its settings stay.
    func disable(_ id: String) async throws
    /// Of a plugin that is turned on. The same link serves until the state leaves `ready`.
    func screens(of id: String) async throws -> any PluginScreens
    /// Its dictionary, a key to a word or to an object of plural forms, together with the daemon's own `err.*` and `notice.*`.
    /// An empty id: the daemon's own alone, locked or not.
    func words(of id: String, language: String) async throws -> JSON
}
