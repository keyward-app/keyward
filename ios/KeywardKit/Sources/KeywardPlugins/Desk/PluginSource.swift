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

    public init(id: String, title: String, icon: String, version: String, about: PluginText, permissions: [PluginPermission], added: [PluginPermission] = [], isUnverified: Bool = false, isEnabled: Bool) {
        (self.id, self.title, self.icon, self.version, self.about) = (id, title, icon, version, about)
        (self.permissions, self.added, self.isUnverified, self.isEnabled) = (permissions, added, isUnverified, isEnabled)
    }
}

/// How this app stands with the daemon that runs the plugins.
public enum PluginsState: Hashable, Sendable {
    /// No daemon on this Mac: plugins are not spoken of, but for a line in the settings.
    case absent
    /// It does not know the plugins' screens yet.
    case tooOld(version: String)
    case locked
    /// It has the vault of another account open.
    case otherAccount(daemon: String, app: String)
    case ready([PluginInfo])
}

/// The daemon as the screens see it. `DaemonSession` in the app, recorded answers in the demo.
///
/// `states` gives the state now and then every change of it, and serves one reader. What `unlock`, `switchAccount` and `enable` lead to comes
/// there too: the calls themselves only say that they were carried out, or throw a `PluginRefusal`.
public protocol PluginSource: Sendable {
    var states: AsyncStream<PluginsState> { get async }
    /// Asks the person: a finger or the password, by the daemon's own means.
    func unlock() async throws
    /// Turns the daemon to the account that is open here.
    func switchAccount() async throws
    /// `agreed`: the rights the person was shown. The daemon refuses when the plugin asks for others by now.
    func enable(_ id: String, agreed: [PluginPermission]) async throws
    /// Of a plugin that is turned on. The same link serves until the state leaves `ready`.
    func screens(of id: String) async throws -> any PluginScreens
    /// Its dictionary, a key to a word or to an object of plural forms, together with the daemon's own `err.*`.
    func words(of id: String, language: String) async throws -> JSON
}
