#if os(macOS)
import KeywardKit

/// The lists of the Security section, the most serious first.
public enum SecurityReason: String, CaseIterable, Sendable {
    case reused, duplicates, expired, expiring, old, weak

    var kind: HealthReason.Kind? {
        switch self {
        case .reused: .reused
        case .duplicates: .duplicate
        case .expired: .expired
        case .expiring: .expiresSoon
        case .old: .oldPassword
        case .weak: nil
        }
    }

    public var title: Words {
        switch self {
        case .reused: Words("Reused passwords")
        case .duplicates: Words("Duplicates")
        case .expired: Words("Expired cards")
        case .expiring: Words("Expiring soon")
        case .old: Words("Old passwords")
        case .weak: Words("Weak passwords")
        }
    }

    /// Under the heading of the section, which says the rest.
    public var short: Words {
        switch self {
        case .reused: Words("Reused")
        case .expired: Words("Expired")
        case .old: Words("Old")
        case .weak: Words("Weak")
        case .expiring: Words("Expiring")
        case .duplicates: title
        }
    }

    /// What the list is made by.
    public var note: Words {
        switch self {
        case .reused: Words("One password opens several of these. Items with the same password stand together.")
        case .duplicates: Words("The same login more than once. Copies stand together and can be merged.")
        case .expired: Words("Their month has passed.")
        case .expiring: Words("Three months or less are left.")
        case .old: Words("Not changed for over a year. Only passwords whose date the server keeps are here.")
        case .weak: Words("An estimate by length and kinds of characters. Words of a dictionary are not recognised.")
        }
    }

    /// Its count is a guess and not a fact.
    public var isEstimate: Bool { self == .weak }
}

/// Why an item needs a look, and the items it is about.
public struct SecurityLine: Equatable, Sendable {
    public let reason: SecurityReason
    public let words: Words
    public let others: [String]
}

/// The health of the vault as the Security section shows it, for the items of the chosen vault.
public struct SecurityBoard: Sendable {
    private let health: VaultHealth
    private let items: [String: Item]

    public init(_ health: VaultHealth, _ items: [Item]) {
        self.health = health
        // An item that has gone since the health was made is in no list.
        self.items = Dictionary(items.map { ($0.id, $0) }) { a, _ in a }
    }

    private func ids(_ reason: SecurityReason) -> [String] { (reason.kind.map(health.items(with:)) ?? health.weak).filter { items[$0] != nil } }
    public func count(_ reason: SecurityReason) -> Int { ids(reason).count }

    /// Every item once, under the first of its reasons, so the counts of these add up to the items there are. Reasons without any are left out.
    public var groups: [(reason: SecurityReason, items: [Item])] {
        var seen = Set<String>()
        return SecurityReason.allCases.map { reason in (reason, list(reason).filter { seen.insert($0.id).inserted }) }.filter { !$0.1.isEmpty }
    }

    /// Items that are about one another stand together; the rest is by name.
    public func list(_ reason: SecurityReason) -> [Item] {
        let ids = ids(reason), shown = Set(ids)
        let groups: [[String]]
        switch reason {
        case .duplicates: groups = health.duplicates.map { $0.filter(shown.contains) }
        case .reused:
            var seen = Set<String>()
            groups = ids.compactMap { id in
                guard seen.insert(id).inserted else { return nil }
                // A copy of the item has the password too, and is not among those it is reused with.
                var group = [id], at = 0
                while at < group.count {
                    group += health.reused(with: group[at]).filter { shown.contains($0) && seen.insert($0).inserted }
                    at += 1
                }
                return group
            }
        default: groups = ids.map { [$0] }
        }
        func before(_ a: Item, _ b: Item) -> Bool { a.name.localizedStandardCompare(b.name) == .orderedAscending }
        return groups.map { $0.compactMap { items[$0] }.sorted(by: before) }.filter { !$0.isEmpty }.sorted { before($0[0], $1[0]) }.flatMap { $0 }
    }
}

extension VaultHealth {
    /// The most serious first. What is well is not said.
    public func lines(for id: String) -> [SecurityLine] {
        let found: [SecurityLine] = (self[id]?.reasons ?? []).compactMap { reason in
            switch reason {
            case .reused(let others): SecurityLine(reason: .reused, words: Words("Items with the same password: %@", String(others)), others: reused(with: id))
            case .duplicate(let copies): SecurityLine(reason: .duplicates, words: Words("Copies of this item: %@", String(copies)), others: self.copies(of: id))
            case .expired: SecurityLine(reason: .expired, words: Words("The card has expired"), others: [])
            case .expiresSoon(0): SecurityLine(reason: .expiring, words: Words("The card expires this month"), others: [])
            case .expiresSoon(let months): SecurityLine(reason: .expiring, words: Words("Months until the card expires: %@", String(months)), others: [])
            case .oldPassword(let months): SecurityLine(reason: .old, words: Words("Months without a new password: %@", String(months)), others: [])
            case .oneTimeCode, .passkey, .reprompt, .passwordOnly, .nothingToCheck: nil
            }
        }
        return found + (weak.contains(id) ? [SecurityLine(reason: .weak, words: Words("The password looks easy to guess"), others: [])] : [])
    }
}
#endif
