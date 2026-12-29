import KeywardKit

/// One node of a screen: a kind of its own for each thing a plugin can declare.
public indirect enum ScreenNode: Codable, Hashable, Sendable {
    case section(ScreenSection)
    case list([ScreenRow])
    case cards([ScreenRow])
    case table(ScreenTable)
    case tabs(ScreenTabs)
    case select(ScreenSelect)
    case form(ScreenForm)
    /// Text as it is: a log, a manifest.
    case pre(String)
    case editor(ScreenEditor)
    case terminal(ScreenTerminal)
    case danger(ScreenDanger)
    case chips([ScreenChip])
    case actions([ScreenButton])
    case alert(PluginText, Tone)
    case empty(icon: String, title: PluginText, body: PluginText?)
    /// Waiting: a spinner and a word.
    case busy(PluginText)
    case unsupported(Unsupported)

    private enum Keys: String, CodingKey { case rows, cards, text, chips, buttons, tone, icon, title, body }

    public init(from decoder: any Decoder) throws {
        self = try tagged(decoder, unsupported: Self.unsupported) { type in
            let c = try decoder.container(keyedBy: Keys.self)
            switch type {
            case "section": return .section(try ScreenSection(from: decoder))
            case "list": return .list(try c.decode([ScreenRow].self, forKey: .rows))
            case "cards": return .cards(try c.decode([ScreenRow].self, forKey: .cards))
            case "table":
                let table = try ScreenTable(from: decoder)
                guard !table.columns.isEmpty else { throw broken(decoder, "columns") }
                return .table(table)
            case "tabs":
                let tabs = try ScreenTabs(from: decoder)
                guard !tabs.tabs.isEmpty else { throw broken(decoder, "tabs") }
                return .tabs(tabs)
            case "select": return .select(try ScreenSelect(from: decoder))
            case "form":
                let form = try ScreenForm(from: decoder)
                guard Set(form.fields.map(\.id)).count == form.fields.count else { throw broken(decoder, "fields") }
                return .form(form)
            case "pre": return .pre(try c.decode(String.self, forKey: .text))
            case "editor": return .editor(try ScreenEditor(from: decoder))
            case "terminal": return .terminal(try ScreenTerminal(from: decoder))
            case "danger": return .danger(try ScreenDanger(from: decoder))
            case "chips": return .chips(try c.decode([ScreenChip].self, forKey: .chips))
            case "actions": return .actions(try c.decode([ScreenButton].self, forKey: .buttons))
            case "alert": return .alert(try c.decode(PluginText.self, forKey: .text), try c.decodeIfPresent(Tone.self, forKey: .tone) ?? .plain)
            case "empty":
                return .empty(icon: try c.decode(String.self, forKey: .icon), title: try c.decode(PluginText.self, forKey: .title),
                              body: try c.decodeIfPresent(PluginText.self, forKey: .body))
            case "busy": return .busy(try c.decode(PluginText.self, forKey: .text))
            default: return nil
            }
        }
    }

    public func encode(to encoder: any Encoder) throws {
        if case .unsupported(let v) = self { return try v.raw.encode(to: encoder) }
        var c = encoder.container(keyedBy: Keys.self)
        func whole(_ type: String, _ value: some Encodable) throws { try encoder.tag(type); try value.encode(to: encoder) }
        switch self {
        case .section(let v): try whole("section", v)
        case .list(let v): try encoder.tag("list"); try c.encode(v, forKey: .rows)
        case .cards(let v): try encoder.tag("cards"); try c.encode(v, forKey: .cards)
        case .table(let v): try whole("table", v)
        case .tabs(let v): try whole("tabs", v)
        case .select(let v): try whole("select", v)
        case .form(let v): try whole("form", v)
        case .pre(let v): try encoder.tag("pre"); try c.encode(v, forKey: .text)
        case .editor(let v): try whole("editor", v)
        case .terminal(let v): try whole("terminal", v)
        case .danger(let v): try whole("danger", v)
        case .chips(let v): try encoder.tag("chips"); try c.encode(v, forKey: .chips)
        case .actions(let v): try encoder.tag("actions"); try c.encode(v, forKey: .buttons)
        case .alert(let text, let tone):
            try encoder.tag("alert")
            try c.encode(text, forKey: .text)
            if tone != .plain { try c.encode(tone, forKey: .tone) }
        case .empty(let icon, let title, let body):
            try encoder.tag("empty")
            try c.encode(icon, forKey: .icon)
            try c.encode(title, forKey: .title)
            try c.encodeIfPresent(body, forKey: .body)
        case .busy(let v): try encoder.tag("busy"); try c.encode(v, forKey: .text)
        case .unsupported: break
        }
    }
}

/// A heading over what follows; a folded one opens on a press.
public struct ScreenSection: Codable, Hashable, Sendable {
    public let title: PluginText
    public let icon: String
    @Omitted public var tone: Tone
    public let count: Int?
    @Omitted public var folded: Bool
    public let hint: PluginText?
    public let body: [ScreenNode]
}

public struct ScreenTable: Codable, Hashable, Sendable {
    /// The table's filters and sort are kept under it.
    public let id: String
    public let columns: [ScreenColumn]
    @Omitted public var facets: [ScreenFacet]
    public let rows: [ScreenTableRow]
    public let empty: PluginText?
}

public struct ScreenTab: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let title: PluginText
    public let icon: String?
    /// Its body comes from the plugin when it is shown.
    public let load: ScreenAction?
    public let refreshMs: UInt64?
    @Omitted public var body: [ScreenNode]
    private enum CodingKeys: String, CodingKey { case id, title, icon, load, refreshMs = "refresh_ms", body }
}

public struct ScreenTabs: Codable, Hashable, Sendable {
    public let id: String
    @Omitted public var iconsOnly: Bool
    /// The tab shown first, over the one the person had on last.
    public let on: String?
    public let tabs: [ScreenTab]
    private enum CodingKeys: String, CodingKey { case id, iconsOnly = "icons_only", on, tabs }
}

/// A value that is chosen and sent: a namespace for a whole screen.
public struct ScreenSelect: Codable, Hashable, Sendable {
    public let id: String
    public let icon: String
    public let title: PluginText
    public let value: String
    public let options: [Choice]
    public let action: ScreenAction
}

public struct ScreenForm: Codable, Hashable, Sendable {
    public let fields: [ScreenField]
    public let submit: ScreenButton
}

/// Text a person changes and applies; `check` says first what would change.
public struct ScreenEditor: Codable, Hashable, Sendable {
    public let text: String
    public let check: ScreenAction
    public let apply: ScreenAction
}

/// A terminal: `open` gives a stream, the other operations take its id.
public struct ScreenTerminal: Codable, Hashable, Sendable {
    public let open: ScreenAction
    public let read: String
    public let write: String
    public let resize: String
    public let close: String
    /// Where the answer to a question about a host's key goes.
    public let trust: String?
    /// The stream outlives the terminal on the screen; only the person closes it.
    @Omitted public var keep: Bool
}

/// What cannot be taken back: the word in `button.action.confirm` is typed first.
public struct ScreenDanger: Codable, Hashable, Sendable {
    public let title: PluginText
    public let hint: PluginText
    public let button: ScreenButton
}
