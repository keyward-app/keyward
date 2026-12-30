#if os(macOS)
import Foundation
import KeywardKit

/// The rules a trial version left in the plain settings, where anybody can change them. Each is taken over once, by a vault
/// that has none, and can only switch it on.
public struct PlainRules {
    private static let kept = "keptRules"
    private let defaults: UserDefaults

    public init(_ defaults: UserDefaults) { self.defaults = defaults }

    /// The account leaves before its vault was opened by this version: `key`, its setting, goes with the slot.
    public func keep(_ key: String, of account: Account) {
        guard let plain = defaults.object(forKey: key) else { return }
        var rules = KeptRules(stored: defaults.object(forKey: Self.kept))
        rules.keep(plain, of: account)
        defaults.set(rules.stored, forKey: Self.kept)
    }

    /// `account` is nil for the false vault: what was kept is not its own.
    public func take(_ key: String, of account: Account?, into vault: Vault) async throws {
        // While it is not known what was set, the old one is not yet to be thrown away.
        guard await !vault.isRuleInDoubt else { return }
        var rules = KeptRules(stored: defaults.object(forKey: Self.kept))
        let before = account.flatMap { rules.take(for: $0) }
        let known = await vault.secretRule
        if let rule = SecretRule.carried(before, over: known) ?? SecretRule.carried(defaults.object(forKey: key), over: known) {
            do { try await vault.setSecretRule(rule.stored) } catch {
                await vault.doubtRule()
                throw error
            }
        }
        defaults.removeObject(forKey: key)
        if before != nil { defaults.set(rules.stored, forKey: Self.kept) }
    }
}
#endif
