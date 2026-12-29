import Foundation
import KeywardKit

/// A value the Rust side leaves out of the JSON when it is the usual one, and that is read as the usual one
/// when it is missing: `false`, an empty list, the plain tone.
public protocol Omittable: Codable, Hashable {
    static var usual: Self { get }
}

extension Bool: Omittable { public static var usual: Bool { false } }
extension Array: Omittable where Element: Codable & Hashable { public static var usual: [Element] { [] } }
extension Dictionary: Omittable where Key: Codable & Hashable, Value: Codable & Hashable {
    public static var usual: [Key: Value] { [:] }
}
extension JSON: Omittable { public static var usual: JSON { .null } }

@propertyWrapper public struct Omitted<Value: Omittable>: Codable, Hashable {
    public var wrappedValue: Value
    public init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
    public init(from decoder: any Decoder) throws { wrappedValue = try Value(from: decoder) }
    public func encode(to encoder: any Encoder) throws { try wrappedValue.encode(to: encoder) }
}

extension Omitted: Sendable where Value: Sendable {}

/// A value the Rust side writes as `null` when there is none.
@propertyWrapper public struct WrittenNull<Value: Codable & Hashable & Sendable>: Codable, Hashable, Sendable {
    public var wrappedValue: Value?
    public init(wrappedValue: Value?) { self.wrappedValue = wrappedValue }
}

// The synthesized coding of a type in this module picks these over the plain ones.
extension KeyedDecodingContainer {
    func decode<T>(_: Omitted<T>.Type, forKey key: Key) throws -> Omitted<T> {
        Omitted(wrappedValue: try decodeIfPresent(T.self, forKey: key) ?? T.usual)
    }
    func decode<T>(_: WrittenNull<T>.Type, forKey key: Key) throws -> WrittenNull<T> {
        WrittenNull(wrappedValue: try decodeIfPresent(T.self, forKey: key))
    }
}
extension KeyedEncodingContainer {
    mutating func encode<T>(_ value: Omitted<T>, forKey key: Key) throws {
        if value.wrappedValue != T.usual { try encode(value.wrappedValue, forKey: key) }
    }
    mutating func encode<T>(_ value: WrittenNull<T>, forKey key: Key) throws {
        if let v = value.wrappedValue { try encode(v, forKey: key) } else { try encodeNil(forKey: key) }
    }
}

/// A word from a closed list on the Rust side. One this app does not know stays as it came, so that a newer
/// plugin's word costs a colour and not the page; `switch` over it needs a `default`.
public protocol OpenWord: RawRepresentable, Codable, Hashable, Sendable where RawValue == String {}

/// Something this app cannot draw: a kind it does not know, or a known one that does not hold together. The
/// screen says so in its place, and the rest of the page stands.
public struct Unsupported: Hashable, Sendable {
    public enum Reason: Hashable, Sendable {
        case unknown
        /// Where it broke, as a path of keys. Never the values: they may be somebody's data.
        case malformed(String)
    }
    public let type: String
    public let reason: Reason
    /// As it came, so that it can be written back.
    let raw: JSON
}

/// The tag that says which case of an enum a JSON object is.
struct TagKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(_ name: String) { stringValue = name }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
    static let type = TagKey("type"), kind = TagKey("kind")
}

/// An enum tagged from inside, as serde writes it. `read` gives `nil` for a tag it does not know.
func tagged<T>(_ decoder: any Decoder, by tag: TagKey = .type, unsupported: (Unsupported) -> T, read: (String) throws -> T?) throws -> T {
    // Without a tag there is no telling what it was meant to be; an entry of a list still must not take the list down.
    let name = (try? decoder.container(keyedBy: TagKey.self).decode(String.self, forKey: tag)) ?? ""
    func raw() throws -> JSON { try JSON(from: decoder) }
    do {
        if !name.isEmpty, let value = try read(name) { return value }
        return unsupported(Unsupported(type: name, reason: .unknown, raw: try raw()))
    } catch {
        return unsupported(Unsupported(type: name, reason: .malformed(place(of: error, under: decoder.codingPath.count)), raw: try raw()))
    }
}

/// Where a decoding broke. The error's own words quote the value, so only its path is used.
func place(of error: any Error, under depth: Int = 0) -> String {
    let path: [any CodingKey] = switch error {
    case DecodingError.keyNotFound(let key, let c): c.codingPath + [key]
    case DecodingError.typeMismatch(_, let c), DecodingError.valueNotFound(_, let c), DecodingError.dataCorrupted(let c): c.codingPath
    default: []
    }
    return path.dropFirst(depth).map { $0.intValue.map(String.init) ?? $0.stringValue }.joined(separator: ".")
}

func broken(_ decoder: any Decoder, _ key: String) -> DecodingError {
    .dataCorrupted(.init(codingPath: decoder.codingPath + [TagKey(key)], debugDescription: "does not hold together"))
}

extension Encoder {
    func tag(_ name: String, as key: TagKey = .type) throws {
        var c = container(keyedBy: TagKey.self)
        try c.encode(name, forKey: key)
    }
}

/// Something a person reads: a key of the plugin's dictionary, or a value as it is.
public enum PluginText: Codable, Hashable, Sendable {
    /// The arguments are an object of words, numbers, lists and texts, or `null`.
    case key(String, args: JSON = .null)
    case raw(String)

    private enum Keys: String, CodingKey { case key, args, raw }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        if let key = try c.decodeIfPresent(String.self, forKey: .key) {
            self = .key(key, args: try c.decodeIfPresent(JSON.self, forKey: .args) ?? .null)
        } else {
            self = .raw(try c.decode(String.self, forKey: .raw))
        }
    }
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        switch self {
        case .key(let key, let args):
            try c.encode(key, forKey: .key)
            if !args.isNull { try c.encode(args, forKey: .args) }
        case .raw(let value): try c.encode(value, forKey: .raw)
        }
    }

    /// A text among a text's arguments, where the argument is one.
    public init?(argument: JSON) {
        guard argument.isObject, let text: PluginText = try? argument.decoded() else { return nil }
        self = text
    }
}

/// A pair written as an array of two: a value and its words, a step and its line.
public struct Choice: Codable, Hashable, Sendable {
    public let value: String
    public let label: PluginText
    public init(from decoder: any Decoder) throws {
        var c = try decoder.unkeyedContainer()
        value = try c.decode(String.self)
        label = try c.decode(PluginText.self)
    }
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(value)
        try c.encode(label)
    }
}

extension JSON {
    /// A part of an answer read as what it is: a reply's `data` as a tab's body.
    public func decoded<T: Decodable>(as _: T.Type = T.self) throws -> T { try JSONDecoder().decode(T.self, from: data()) }
}
