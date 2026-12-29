import KeywardKit

/// The colour a state is said in. Plain for a word this app does not know.
public struct Tone: OpenWord, Omittable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let plain = Tone(rawValue: "plain"), ok = Tone(rawValue: "ok"), warn = Tone(rawValue: "warn"),
        bad = Tone(rawValue: "bad"), accent = Tone(rawValue: "accent")
    public static var usual: Tone { .plain }
}

/// Which fields of which vault item the daemon reads, behind the person's finger, and where in the payload
/// their values go. The app only names them.
public struct ScreenFill: Codable, Hashable, Sendable {
    public let entryID: String
    public let fields: [String]
    public let into: String
    private enum CodingKeys: String, CodingKey { case entryID = "entry_id", fields, into }
}

/// What pressing something does: an operation of the plugin's.
public struct ScreenAction: Codable, Hashable, Sendable {
    public let op: String
    @Omitted public var payload: JSON
    /// The word a person types before it goes.
    public let confirm: String?
    /// The first press arms it, the second carries it out.
    @Omitted public var twice: Bool
    public let fill: ScreenFill?

    public init(op: String, payload: JSON = .null, confirm: String? = nil, twice: Bool = false, fill: ScreenFill? = nil) {
        self.op = op
        self.payload = payload
        self.confirm = confirm
        self.twice = twice
        self.fill = fill
    }
}

/// A button. An icon alone when it has no label: then `title` is its words for the tooltip and VoiceOver.
public struct ScreenButton: Codable, Hashable, Sendable {
    public let label: PluginText?
    public let icon: String?
    public let title: PluginText
    @Omitted public var tone: Tone
    @Omitted public var primary: Bool
    @Omitted public var disabled: Bool
    @Omitted public var busy: Bool
    public let action: ScreenAction
}

/// A state (`dot`) or a kind, in a word and a colour.
public struct ScreenChip: Codable, Hashable, Sendable {
    public let label: PluginText
    @Omitted public var tone: Tone
    public let icon: String?
    public let title: PluginText?
    @Omitted public var dot: Bool
}

/// A row of a list, or a card of a grid.
public struct ScreenRow: Codable, Hashable, Sendable, Identifiable {
    public let key: String
    public let icon: String
    @Omitted public var tone: Tone
    @Omitted public var busy: Bool
    public let title: PluginText
    @Omitted public var mono: Bool
    public let subtitle: PluginText?
    @Omitted public var chips: [ScreenChip]
    /// Said in the row's tone.
    public let note: PluginText?
    public let code: String?
    /// Seconds since the epoch.
    public let at: UInt64?
    @Omitted public var actions: [ScreenButton]
    public let open: ScreenAction?
    public var id: String { key }
}

public struct ScreenColumn: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let title: PluginText
    @Omitted public var sortable: Bool
    @Omitted public var mono: Bool
}

public struct ScreenFacet: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let title: PluginText
    public let icon: String
}

public enum ScreenCell: Codable, Hashable, Sendable {
    case text(PluginText)
    case chip(ScreenChip)
    /// Seconds since the epoch.
    case ago(UInt64)
    case empty
    case unsupported(Unsupported)

    private enum Keys: String, CodingKey { case text, chip, at }

    public init(from decoder: any Decoder) throws {
        self = try tagged(decoder, unsupported: Self.unsupported) { type in
            let c = try decoder.container(keyedBy: Keys.self)
            return switch type {
            case "text": .text(try c.decode(PluginText.self, forKey: .text))
            case "chip": .chip(try c.decode(ScreenChip.self, forKey: .chip))
            case "ago": .ago(try c.decode(UInt64.self, forKey: .at))
            case "empty": .empty
            default: nil
            }
        }
    }
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        switch self {
        case .text(let v): try encoder.tag("text"); try c.encode(v, forKey: .text)
        case .chip(let v): try encoder.tag("chip"); try c.encode(v, forKey: .chip)
        case .ago(let v): try encoder.tag("ago"); try c.encode(v, forKey: .at)
        case .empty: try encoder.tag("empty")
        case .unsupported(let v): try v.raw.encode(to: encoder)
        }
    }
}

public struct ScreenTableRow: Codable, Hashable, Sendable, Identifiable {
    public let key: String
    /// By column.
    public let cells: [String: ScreenCell]
    @Omitted public var facets: [String: String]
    /// What a column sorts by when it is not the cell's text: a word or a number.
    @Omitted public var sort: [String: JSON]
    public let open: ScreenAction?
    @Omitted public var actions: [ScreenButton]
    public var id: String { key }
}

/// What kind of vault item a field picks.
public struct ItemPick: OpenWord {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let note = ItemPick(rawValue: "note")
}

public enum ScreenFieldKind: Codable, Hashable, Sendable {
    case text
    /// Never echoed into the form, and emptied as it is sent.
    case secret
    /// Many lines.
    case area
    case number(min: Int64, max: Int64)
    case select([Choice])
    /// Several words, typed or picked from those offered; sent joined by commas.
    case tags([String])
    /// Sent as `true` or `false`.
    case toggle
    /// One of the vault's items; its id is sent.
    case item(ItemPick)
    case unsupported(Unsupported)

    private enum Keys: String, CodingKey { case min, max, options, itemKind = "item_kind" }

    public init(from decoder: any Decoder) throws {
        self = try tagged(decoder, by: .kind, unsupported: Self.unsupported) { kind in
            let c = try decoder.container(keyedBy: Keys.self)
            switch kind {
            case "text": return .text
            case "secret": return .secret
            case "area": return .area
            case "number":
                let (min, max) = (try c.decode(Int64.self, forKey: .min), try c.decode(Int64.self, forKey: .max))
                guard min <= max else { throw broken(decoder, "min") }
                return .number(min: min, max: max)
            case "select":
                let options = try c.decode([Choice].self, forKey: .options)
                guard !options.isEmpty else { throw broken(decoder, "options") }
                return .select(options)
            case "tags": return .tags(try c.decode([String].self, forKey: .options))
            case "toggle": return .toggle
            case "item":
                let pick = try c.decode(ItemPick.self, forKey: .itemKind)
                return pick == .note ? .item(pick) : nil
            default: return nil
            }
        }
    }
    public func encode(to encoder: any Encoder) throws {
        if case .unsupported(let v) = self { return try v.raw.encode(to: encoder) }
        var c = encoder.container(keyedBy: Keys.self)
        func tag(_ name: String) throws { try encoder.tag(name, as: .kind) }
        switch self {
        case .text: try tag("text")
        case .secret: try tag("secret")
        case .area: try tag("area")
        case .number(let min, let max): try tag("number"); try c.encode(min, forKey: .min); try c.encode(max, forKey: .max)
        case .select(let options): try tag("select"); try c.encode(options, forKey: .options)
        case .tags(let options): try tag("tags"); try c.encode(options, forKey: .options)
        case .toggle: try tag("toggle")
        case .item(let pick): try tag("item"); try c.encode(pick, forKey: .itemKind)
        case .unsupported: break
        }
    }
}

public struct ScreenField: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let label: PluginText
    public let kind: ScreenFieldKind
    public let hint: PluginText?
    /// Always `nil` for a secret, even if a plugin sent one.
    public let value: String?

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        label = try c.decode(PluginText.self, forKey: .label)
        hint = try c.decodeIfPresent(PluginText.self, forKey: .hint)
        let value = try c.decodeIfPresent(String.self, forKey: .value)
        let kind = try c.decode(ScreenFieldKind.self, forKey: .kind)
        if case .toggle = kind, let value, value != "true", value != "false" {
            // Shown as off it would be saved as off.
            self.kind = .unsupported(Unsupported(type: "toggle", reason: .malformed("value"), raw: ["kind": "toggle"]))
        } else {
            self.kind = kind
        }
        self.value = kind == .secret ? nil : value
    }
}
