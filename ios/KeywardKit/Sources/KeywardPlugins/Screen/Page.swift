import KeywardKit

public struct ScreenCrumb: Codable, Hashable, Sendable {
    public let label: PluginText
    public let action: ScreenAction
}

/// One of the connections a section works with.
public struct SwitchItem: Codable, Hashable, Sendable, Identifiable {
    public let key: String
    public let label: PluginText
    public let hint: PluginText?
    public let icon: String?
    public let dot: Tone?
    public let route: String
    public var id: String { key }
}

public struct ScreenSwitcher: Codable, Hashable, Sendable {
    public let current: String
    public let items: [SwitchItem]
    public let add: ScreenButton?
    /// The catalogue's route and name.
    public let all: SwitchItem?
}

/// A whole screen, a drawer's or a dialogue's contents.
public struct ScreenPage: Codable, Hashable, Sendable {
    @WrittenNull public var title: PluginText?
    public let icon: String?
    public let subtitle: PluginText?
    public let crumb: ScreenCrumb?
    public let switcher: ScreenSwitcher?
    @Omitted public var chips: [ScreenChip]
    @Omitted public var actions: [ScreenButton]
    public let body: [ScreenNode]
    /// Ask again in this many milliseconds.
    public let refreshMs: UInt64?
    private enum CodingKeys: String, CodingKey { case title, icon, subtitle, crumb, switcher, chips, actions, body, refreshMs = "refresh_ms" }

    /// The buttons of the head. The switcher itself is the sidebar's; only its "add" is kept, last.
    public var buttons: [ScreenButton] { actions + (switcher?.add.map { [$0] } ?? []) }
}

/// What an action leaves behind.
public struct ScreenReply: Codable, Hashable, Sendable {
    /// Go to this route.
    public let go: String?
    /// Go to this vault item.
    public let item: String?
    public let drawer: ScreenPage?
    @Omitted public var closeDrawer: Bool
    public let dialog: ScreenPage?
    @Omitted public var closeDialog: Bool
    public let toast: PluginText?
    /// Ask for the screen again.
    @Omitted public var refresh: Bool
    /// For the node that asked: a tab's body, an editor's check, a stream's chunk.
    @Omitted public var data: JSON
    private enum CodingKeys: String, CodingKey {
        case go, item, drawer, closeDrawer = "close_drawer", dialog, closeDialog = "close_dialog", toast, refresh, data
    }
}

/// What a tab's `load` gives in `data`.
public struct TabBody: Codable, Hashable, Sendable {
    public let body: [ScreenNode]
}

/// What an editor's `check` gives in `data`: `before` is `nil` for something new.
public struct EditorCheck: Codable, Hashable, Sendable {
    @WrittenNull public var before: String?
    public let after: String
}

/// What a terminal's `open` gives in `data`.
public struct TerminalStream: Codable, Hashable, Sendable {
    public let stream: String
}

/// A terminal's output since its cursor. The cursor is the plugin's and goes back as it came.
public struct TerminalChunk: Codable, Hashable, Sendable {
    public enum State: String, Codable, Sendable { case connecting, verify, authenticating, open, closed }
    public struct Ask: Codable, Hashable, Sendable {
        public let text: PluginText
        /// A value to compare: the fingerprint of a host's key.
        public let code: String?
    }
    /// Base64.
    public let data: String?
    public let cursor: JSON
    public let state: State
    public let error: String?
    public let ask: Ask?
}
