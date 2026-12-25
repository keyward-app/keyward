import Foundation

/// Server objects are kept whole: a write replaces an item entirely, so a field
/// this app does not know must go back exactly as it came.
public enum JSON: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([JSON])
    case object([String: JSON])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Int64.self) { self = .int(v) }
        else if let v = try? c.decode(Double.self) { self = .double(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSON].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSON].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .int(let v): try c.encode(v)
        case .double(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    public static func parse(_ data: Data) throws -> JSON {
        try JSONDecoder().decode(JSON.self, from: data).camelCased
    }

    public func data() throws -> Data { try JSONEncoder().encode(self) }

    /// Old servers answer in PascalCase, new ones in camelCase.
    private var camelCased: JSON {
        switch self {
        case .array(let items): .array(items.map(\.camelCased))
        case .object(let fields):
            .object(Dictionary(fields.map { ($0.prefix(1).lowercased() + $0.dropFirst(), $1.camelCased) }) { first, _ in first })
        default: self
        }
    }

    public subscript(key: String) -> JSON {
        get {
            guard case .object(let fields) = self else { return .null }
            return fields[key] ?? .null
        }
        set {
            var fields: [String: JSON] = [:]
            if case .object(let current) = self { fields = current }
            fields[key] = newValue
            self = .object(fields)
        }
    }

    public var isNull: Bool { self == .null }
    public var isObject: Bool { if case .object = self { true } else { false } }

    public var text: String? {
        guard case .string(let v) = self, !v.isEmpty else { return nil }
        return v
    }

    public var array: [JSON] { if case .array(let v) = self { v } else { [] } }

    public var int: Int? {
        switch self {
        case .int(let v): Int(exactly: v)
        case .string(let v): Int(v)
        default: nil
        }
    }

    public var flag: Bool { self == .bool(true) }
}

extension JSON: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByNilLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(integerLiteral value: Int64) { self = .int(value) }
    public init(nilLiteral: ()) { self = .null }
    public init(arrayLiteral elements: JSON...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, JSON)...) { self = .object(Dictionary(elements) { $1 }) }

    public init(_ value: String?) { self = value.map(JSON.string) ?? .null }
    public init(_ value: Int?) { self = value.map { .int(Int64($0)) } ?? .null }
}
