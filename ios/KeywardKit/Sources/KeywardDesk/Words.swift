#if os(macOS)
/// Words of the app's catalogue: the key is the English text, the arguments go where `%@` stands.
public struct Words: Equatable, Sendable {
    public let key: String
    public let args: [String]

    public init(_ key: String, _ args: String...) { (self.key, self.args) = (key, args) }
}
#endif
