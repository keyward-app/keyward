import CryptoKit
import Foundation

/// How the secrets of an account were protected here, while it is signed out. What is kept names neither the person nor the server.
public struct KeptRules {
    private static let lost = "lost"

    private var rules: [String: Any]
    /// Not nil once the list could not be read, and kept with it from then on: whose rules were in it is not known,
    /// so everybody counts as protected but these, who have had their answer since.
    private var settled: Set<String>?

    public init(stored: Any?) {
        rules = stored as? [String: Any] ?? [:]
        let note = rules.removeValue(forKey: Self.lost)
        if note != nil || (stored != nil && !(stored is [String: Any])) { settled = Set(note as? [String] ?? []) }
    }

    /// `witness`: the same list from another place. A list that is not what it says was changed by somebody else, and is lost.
    /// Without one the list is believed: a trial version left none.
    public init(stored: Any?, witness: Data?) {
        self.init(stored: stored)
        if let witness, witness != self.witness { self.init(stored: Data()) }
    }

    public var witness: Data? {
        stored.map { list in
            let lines = list.keys.sorted().map { "\($0) \((list[$0] as? Data)?.base64EncodedString() ?? (list[$0] as? [String] ?? []).joined(separator: ","))" }
            return Data(SHA256.hash(data: Data(lines.joined(separator: "\n").utf8)))
        }
    }

    /// `nil` when there is nothing to keep.
    public var stored: [String: Any]? {
        guard let settled else { return rules.isEmpty ? nil : rules }
        return rules.merging([Self.lost: settled.sorted()]) { $1 }
    }

    public mutating func keep(_ rule: Any?, of account: Account) {
        rules[Self.name(account)] = rule.map { $0 as? Data ?? Data() }
        settled?.insert(Self.name(account))
    }

    /// What cannot be read comes back as empty data, which is not the same as never set.
    public mutating func take(for account: Account) -> Data? {
        let name = Self.name(account), found = rules.removeValue(forKey: name)
        let isUnknown = settled?.insert(name).inserted == true
        return found.map { $0 as? Data ?? Data() } ?? (isUnknown ? Data() : nil)
    }

    private static func name(_ account: Account) -> String {
        let whole = [account.server.kind.rawValue, account.server.base.absoluteString, account.id].joined(separator: "\n")
        return SHA256.hash(data: Data(whole.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
