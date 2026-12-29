import CryptoKit
import Foundation

/// How the secrets of an account were protected here, while it is signed out. What is kept names neither the person nor the server.
public struct KeptRules {
    private var rules: [String: Any]
    private var isUnreadable: Bool

    public init(stored: Any?) {
        rules = stored as? [String: Any] ?? [:]
        isUnreadable = stored != nil && !(stored is [String: Any])
    }

    /// `nil` when there is nothing to keep.
    public var stored: [String: Any]? { rules.isEmpty ? nil : rules }

    public mutating func keep(_ rule: Any?, of account: Account) { rules[Self.name(account)] = rule.map { $0 as? Data ?? Data() } }

    /// What cannot be read comes back as empty data, which is not the same as never set.
    public mutating func take(for account: Account) -> Data? {
        let found = rules.removeValue(forKey: Self.name(account))
        defer { isUnreadable = false }
        return found.map { $0 as? Data ?? Data() } ?? (isUnreadable ? Data() : nil)
    }

    private static func name(_ account: Account) -> String {
        let whole = [account.server.kind.rawValue, account.server.base.absoluteString, account.id].joined(separator: "\n")
        return SHA256.hash(data: Data(whole.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
