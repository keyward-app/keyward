import Foundation

/// How an item stands, the most serious first.
public enum HealthLevel: Int, CaseIterable, Comparable, Sendable {
    case critical, action, warning, healthy, unknown

    /// The more serious one is the smaller.
    public static func < (a: HealthLevel, b: HealthLevel) -> Bool { a.rawValue < b.rawValue }
}

/// Why it stands so. The words are the app's.
public enum HealthReason: Hashable, Sendable {
    /// Other items, which are not copies of this one, have the same password.
    case reused(others: Int)
    /// The same record is in the vault more than once.
    case duplicate(copies: Int)
    case expired
    /// Zero in the month it expires.
    case expiresSoon(months: Int)
    case oldPassword(months: Int)
    case oneTimeCode, passkey, reprompt
    case passwordOnly, nothingToCheck

    public enum Kind: CaseIterable, Sendable { case reused, duplicate, expired, expiresSoon, oldPassword, oneTimeCode, passkey, reprompt, passwordOnly, nothingToCheck }

    public var kind: Kind {
        switch self {
        case .reused: .reused
        case .duplicate: .duplicate
        case .expired: .expired
        case .expiresSoon: .expiresSoon
        case .oldPassword: .oldPassword
        case .oneTimeCode: .oneTimeCode
        case .passkey: .passkey
        case .reprompt: .reprompt
        case .passwordOnly: .passwordOnly
        case .nothingToCheck: .nothingToCheck
        }
    }

    public var level: HealthLevel {
        switch self {
        case .reused, .expired: .critical
        case .expiresSoon: .action
        case .duplicate, .oldPassword: .warning
        case .oneTimeCode, .passkey, .reprompt: .healthy
        case .passwordOnly, .nothingToCheck: .unknown
        }
    }
}

public struct ItemHealth: Equatable, Sendable {
    /// The most serious first, and never empty.
    public let reasons: [HealthReason]
    public var level: HealthLevel { reasons[0].level }
}

/// What the vault's items say of themselves, by the desktop's rules. Making one opens every password,
/// so make it off the main thread and once for a snapshot. It holds ids and numbers only.
public struct VaultHealth: Sendable {
    /// Of the live items; one in the trash is not checked.
    private let found: [String: ItemHealth]
    private let order: [String]
    private let partners: [String: [String]]
    private let copies: [String: [String]]
    /// Items that are one record, two or more in a group.
    public let duplicates: [[String]]
    /// Logins whose password is easy to guess. The desktop had no such check, so it changes no item's level.
    public let weak: [String]

    public init(_ items: [Item], now: Date = .now, calendar: Calendar = .current) {
        // A plugin's service item, as the desktop marks it.
        let live = items.filter { item in !item.isTrashed && !item.fields.contains { $0.name.trimmed.lowercased() == "kw-hidden" } }
        let passwords = live.map { $0.kind == .login ? $0.value("password").flatMap { $0.isEmpty ? nil : $0 } : nil }
        let same = Dictionary(grouping: live.indices.filter { passwords[$0] != nil }) { passwords[$0]! }
        let twins = Self.copies(live) { passwords[$0] != nil && passwords[$0] == passwords[$1] }

        var found: [String: ItemHealth] = [:], partners: [String: [String]] = [:], copies: [String: [String]] = [:]
        for (at, item) in live.enumerated() {
            let own = Set(twins[at]), others = (passwords[at].flatMap { same[$0] } ?? []).filter { $0 != at && !own.contains($0) }
            if !own.isEmpty { copies[item.id] = twins[at].map { live[$0].id } }
            if !others.isEmpty { partners[item.id] = others.map { live[$0].id } }
            found[item.id] = ItemHealth(reasons: Self.reasons(item, copies: own.count, others: others.count, now: now, calendar: calendar))
        }
        self.found = found
        self.partners = partners
        self.copies = copies
        order = live.map(\.id)
        weak = live.indices.filter { passwords[$0].map { PasswordStrength($0) == .weak } ?? false }.map { live[$0].id }

        var seen = Set<String>(), groups: [[String]] = []
        for id in order where copies[id] != nil && !seen.contains(id) {
            let group = Self.group(of: id, copies)
            seen.formUnion(group)
            groups.append(group)
        }
        duplicates = groups
    }

    public subscript(id: String) -> ItemHealth? { found[id] }

    /// In the order of the snapshot, as every list here.
    public func items(at level: HealthLevel) -> [String] { order.filter { found[$0]?.level == level } }
    public func items(with kind: HealthReason.Kind) -> [String] { order.filter { found[$0]!.reasons.contains { $0.kind == kind } } }
    public func count(_ level: HealthLevel) -> Int { found.values.count { $0.level == level } }
    /// Of the whole vault.
    public var worst: HealthLevel { found.values.map(\.level).min() ?? .unknown }

    /// The other records with this item's password; its copies are not among them.
    public func reused(with id: String) -> [String] { partners[id] ?? [] }
    public func copies(of id: String) -> [String] { copies[id] ?? [] }
    /// What a merge is offered for: the item first, then its copies and their copies.
    public func mergeGroup(of id: String) -> [String] { Self.group(of: id, copies) }

    private static func group(of id: String, _ copies: [String: [String]]) -> [String] {
        var out = [id], seen: Set = [id], at = 0
        while at < out.count {
            for next in copies[out[at]] ?? [] where seen.insert(next).inserted { out.append(next) }
            at += 1
        }
        return out
    }

    // MARK: Rules

    private static func reasons(_ item: Item, copies: Int, others: Int, now: Date, calendar: Calendar) -> [HealthReason] {
        var out: [HealthReason] = []
        if let left = monthsLeft(item, now, calendar) {
            if left < 0 { out.append(.expired) } else if left <= 3 { out.append(.expiresSoon(months: left)) }
        }
        if item.kind == .login, let date = item.passwordChanged {
            let days = Int((now.timeIntervalSince(date) / 86_400).rounded(.down))
            if days > 365 { out.append(.oldPassword(months: days / 30)) }
        }
        if item.hasTOTP { out.append(.oneTimeCode) }
        if item.hasPasskey { out.append(.passkey) }
        if item.needsReprompt { out.append(.reprompt) }
        if copies > 0 { out.append(.duplicate(copies: copies)) }
        if others > 0 { out.append(.reused(others: others)) }
        if out.isEmpty { return [item.kind == .login ? .passwordOnly : .nothingToCheck] }
        return HealthLevel.allCases.flatMap { level in out.filter { $0.level == level } }
    }

    /// Whole months to a card's expiry: negative once it has passed.
    private static func monthsLeft(_ item: Item, _ now: Date, _ calendar: Calendar) -> Int? {
        func number(_ field: String) -> Int? { item.value(field).flatMap { Int($0.trimmed) } }
        guard let month = number("expMonth"), (1...12).contains(month), let year = number("expYear"), (0...9999).contains(year) else { return nil }
        // The card's own calendar, whatever the device counts years by.
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let today = gregorian.dateComponents([.year, .month], from: now)
        return ((year < 100 ? 2000 + year : year) - today.year!) * 12 + month - today.month!
    }

    // MARK: Copies

    /// One service and one login: an import done twice, or an old copy with the password before the last change.
    /// Without a login the password must be the same too. By index, in the order of `items`.
    private static func copies(_ items: [Item], samePassword: (Int, Int) -> Bool) -> [[Int]] {
        struct Marks { let name: String, brands: Set<String>, words: Set<String> }
        let marks = items.map { item -> Marks in
            let name = item.name.trimmed.lowercased()
            var brands = Set(item.uris.compactMap(host).compactMap(brand))
            if name.wholeMatch(of: /[^\s\/]+\.[a-z]{2,}/) != nil, let own = brand(ofHost: name) { brands.insert(own) }
            return Marks(name: name, brands: brands, words: Set(name.matches(of: /[\p{L}\p{N}]{3,}/).map { String($0.output) }))
        }
        var out = [[Int]](repeating: [], count: items.count)
        let logins = Dictionary(grouping: items.indices.filter { items[$0].kind == .login }) { items[$0].subtitle.trimmed.lowercased() }
        for (login, group) in logins where group.count > 1 {
            var byName: [String: [Int]] = [:], byBrand: [String: [Int]] = [:], byWord: [String: [Int]] = [:]
            for at in group {
                byName[marks[at].name, default: []].append(at)
                for brand in marks[at].brands { byBrand[brand, default: []].append(at) }
                for word in marks[at].words { byWord[word, default: []].append(at) }
            }
            for at in group {
                var near = Set(byName[marks[at].name] ?? [])
                for brand in marks[at].brands { near.formUnion(byBrand[brand] ?? []); near.formUnion(byWord[brand] ?? []) }
                for word in marks[at].words { near.formUnion(byBrand[word] ?? []) }
                near.remove(at)
                out[at] = near.filter { !login.isEmpty || samePassword(at, $0) }.sorted()
            }
        }
        return out
    }

    /// The host of an address of any scheme, as a browser reads it.
    static func host(_ address: String) -> String? {
        let text = address.trimmed, hasScheme = text.prefixMatch(of: /[A-Za-z][A-Za-z0-9+.\-]*:/) != nil
        guard let host = URL(string: hasScheme ? text : "https://" + text)?.host()?.lowercased(), !host.isEmpty else { return nil }
        return host
    }

    /// "icloud" of "appleid.icloud.com", "bbc" of "www.bbc.co.uk".
    static func brand(ofHost host: String) -> String? {
        let labels = host.lowercased().replacing(/:\d+$/, with: "").split(separator: ".").map(String.init), n = labels.count
        guard n >= 2, !labels.allSatisfy({ $0.allSatisfy(\.isASCIIDigit) }) else { return nil }
        // A country's second level ("co.uk", "com.au") is part of the zone.
        return labels[n >= 3 && labels[n - 1].count == 2 && labels[n - 2].count <= 3 ? n - 3 : n - 2]
    }
}

/// A rough measure, the web client's: the alphabet and the length, where repeats and runs like "aaa" or "1234"
/// count for one character. It knows no dictionary.
public enum PasswordStrength: Int, CaseIterable, Sendable {
    case weak, fair, good, strong

    public init(_ password: String) {
        let codes = password.unicodeScalars.map { Int($0.value) }
        let steps = zip(codes.dropFirst(), codes).map { $0 - $1 }
        let telling = codes.indices.count { $0 < 2 || steps[$0 - 1] != steps[$0 - 2] || abs(steps[$0 - 1]) > 1 }
        var lower = false, upper = false, digit = false, other = false
        for code in codes {
            switch code {
            case 97...122: lower = true
            case 65...90: upper = true
            case 48...57: digit = true
            default: other = true
            }
        }
        let alphabet = (lower ? 26 : 0) + (upper ? 26 : 0) + (digit ? 10 : 0) + (other ? 32 : 0)
        let bits = Double(telling) * log2(Double(max(alphabet, 2)))
        self = bits < 45 ? .weak : bits < 60 ? .fair : bits < 80 ? .good : .strong
    }
}

extension Item {
    /// When the login's password was last replaced, where the server's record tells.
    public var passwordChanged: Date? { record.passwordChanged.flatMap { Session.date(.string($0)) } }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
