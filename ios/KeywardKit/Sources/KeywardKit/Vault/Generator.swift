import Foundation

public enum Generator {
    public struct Password: Codable, Equatable, Sendable {
        public var length = 20
        public var upper = true
        public var lower = true
        public var digits = true
        public var symbols = true
        public var avoidAmbiguous = false
        public init() {}
    }

    public static let lengths = 5...128

    /// `SystemRandomNumberGenerator` is the system CSPRNG, and `randomElement`
    /// draws without modulo bias.
    public static func password(_ options: Password = Password()) -> String {
        var sets = [
            options.upper ? "ABCDEFGHIJKLMNOPQRSTUVWXYZ" : "", options.lower ? "abcdefghijklmnopqrstuvwxyz" : "",
            options.digits ? "0123456789" : "", options.symbols ? "!@#$%^&*" : "",
        ].map { set in set.filter { !options.avoidAmbiguous || !"IOl01".contains($0) } }.filter { !$0.isEmpty }
        if sets.isEmpty { sets = ["abcdefghijklmnopqrstuvwxyz"] }
        let all = sets.joined()
        let length = min(max(options.length, lengths.lowerBound), lengths.upperBound)
        // One of each chosen set, the rest from all of them, then shuffled.
        let picked = sets.map { $0.randomElement()! } + (sets.count..<length).map { _ in all.randomElement()! }
        return String(picked.shuffled())
    }

    public static func passphrase(words count: Int, separator: String, capitalize: Bool, from list: [String]) -> String {
        (0..<count).map { _ in
            let word = list.randomElement()!
            return capitalize ? word.capitalized : word
        }.joined(separator: separator)
    }
}
