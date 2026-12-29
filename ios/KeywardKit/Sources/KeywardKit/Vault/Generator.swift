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

    public struct Passphrase: Equatable, Sendable {
        public var words = 4
        /// One sign, or none.
        public var separator = "-"
        public var capitals = true
        /// After one of the words.
        public var digit = true
        public init() {}
    }

    /// The EFF's long list, 7776 words.
    static let words: [String] = {
        let url = Bundle.module.url(forResource: "eff_large_wordlist", withExtension: "txt")!
        return try! String(contentsOf: url, encoding: .utf8).split(separator: "\n").map { String($0.split(separator: "\t")[1]) }
    }()

    public static func passphrase(_ options: Passphrase = Passphrase()) -> String {
        let count = min(max(options.words, 3), 20), at = options.digit ? Int.random(in: 0..<count) : nil
        return (0..<count).map { i in
            let word = words.randomElement()!
            return (options.capitals ? word.prefix(1).uppercased() + word.dropFirst() : word) + (i == at ? String(Int.random(in: 0...9)) : "")
        }.joined(separator: options.separator)
    }
}
