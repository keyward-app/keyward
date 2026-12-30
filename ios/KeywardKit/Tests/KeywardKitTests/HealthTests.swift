import CryptoKit
import Foundation
import Testing
@testable import KeywardKit

/// The rules are the desktop's: `ui/core/src/model/{signals,reasons}.ts` and `crates/vault/src/read.rs`.
@Suite struct HealthTests {
    private let key: SymmetricKeyPair
    private let now = Date(timeIntervalSince1970: 1_790_000_000) // 2026-09-21
    private let calendar: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = .gmt; return c }()

    init() throws { key = try .generate() }

    private func item(_ id: String, _ name: String, _ kind: ItemKind = .login, _ values: [String: String] = [:], uris: [String] = [],
                      fields: [CustomField] = [], more: JSON = [:]) throws -> Item {
        let sealed = try values.mapValues { JSON.string(try key.seal($0)) }
        var raw: JSON = ["id": .string(id), "type": .int(Int64(kind.rawValue)), "name": .string(try key.seal(name)), "revisionDate": "r1"]
        raw["fields"] = .array(try fields.map { ["type": .int(Int64($0.kind.rawValue)), "name": .string(try key.seal($0.name)), "value": .string(try key.seal($0.value))] })
        if case .object(let extra) = more { for (name, value) in extra { raw[name] = value } }
        var part = raw[kind.part]
        for (name, value) in sealed { part[name] = value }
        if !uris.isEmpty { part["uris"] = .array(try uris.map { ["uri": .string(try key.seal($0))] }) }
        raw[kind.part] = part
        return try #require(Item(raw: raw, ring: KeyRing(user: key, profile: [:])))
    }

    private func health(_ items: [Item]) -> VaultHealth { VaultHealth(items, now: now, calendar: calendar) }
    private func changed(daysAgo days: Double) -> JSON {
        ["login": ["passwordRevisionDate": .string(now.addingTimeInterval(-days * 86_400).formatted(.iso8601))]]
    }

    @Test func aReusedPasswordIsCriticalForEveryItemThatHasIt() throws {
        let h = health([try item("a", "Mail", .login, ["username": "me", "password": "same"]),
                        try item("b", "Bank", .login, ["username": "me", "password": "same"]),
                        try item("c", "Shop", .login, ["username": "me", "password": "own"]),
                        try item("gone", "Old", .login, ["username": "me", "password": "same"], more: ["deletedDate": "2026-01-01T00:00:00Z"]),
                        try item("e", "Empty", .login, ["username": "me"])])
        #expect(h["a"]?.level == .critical && h["a"]?.reasons == [.reused(others: 1)])
        #expect(h["c"]?.reasons == [.passwordOnly] && h["c"]?.level == .unknown)
        #expect(h["e"]?.reasons == [.passwordOnly])
        #expect(h["gone"] == nil)
        #expect(h.items(with: .reused) == ["a", "b"] && h.reused(with: "a") == ["b"] && h.reused(with: "c").isEmpty)
        #expect(h.worst == .critical && h.count(.critical) == 2 && h.count(.unknown) == 2)
    }

    @Test(arguments: [("2026", "8", HealthReason.expired, HealthLevel.critical), ("26", " 09 ", .expiresSoon(months: 0), .action),
                      ("2026", "12", .expiresSoon(months: 3), .action), ("2027", "1", .nothingToCheck, .unknown),
                      ("2026", "13", .nothingToCheck, .unknown), ("soon", "1", .nothingToCheck, .unknown)])
    func aCardExpires(year: String, month: String, reason: HealthReason, level: HealthLevel) throws {
        let card = try item("c", "Card", .card, ["expYear": year, "expMonth": month])
        #expect(health([card])["c"] == ItemHealth(reasons: [reason]) && reason.level == level)
    }

    @Test func aPasswordIsOldAfterAYear() throws {
        let h = health([try item("a", "A", .login, ["username": "1", "password": "p1"], more: changed(daysAgo: 365.9)),
                        try item("b", "B", .login, ["username": "2", "password": "p2"], more: changed(daysAgo: 366)),
                        try item("c", "C", .login, ["username": "3", "password": "p3"], more: ["login": ["passwordRevisionDate": "2024-01-01T00:00:00.1234567Z"]]),
                        try item("d", "D", .login, ["username": "4", "password": "p4"], more: ["login": ["passwordRevisionDate": "never"]])])
        #expect(h["a"]?.reasons == [.passwordOnly] && h["d"]?.reasons == [.passwordOnly])
        #expect(h["b"]?.reasons == [.oldPassword(months: 12)] && h["b"]?.level == .warning)
        #expect(h["c"]?.reasons == [.oldPassword(months: 33)])
        #expect(h.items(with: .oldPassword) == ["b", "c"])
    }

    @Test func whatProtectsAnItemIsHealthy() throws {
        let h = health([try item("a", "A", .login, ["totp": "JBSWY3DPEHPK3PXP"], more: ["reprompt": 1, "login": ["fido2Credentials": [["x": "y"]]]]),
                        try item("n", "N", .note), try item("s", "S", .sshKey, [:], more: ["reprompt": 1])])
        #expect(h["a"]?.level == .healthy && h["a"]?.reasons == [.oneTimeCode, .passkey, .reprompt])
        #expect(h["n"]?.reasons == [.nothingToCheck] && h["s"]?.reasons == [.reprompt])
    }

    @Test func aCopyOfTheSameRecordIsADuplicateAndNotAReuse() throws {
        let a = try item("k1", "KuCoin", .login, ["username": "alex@x", "password": "p"], more: changed(daysAgo: 800))
        let b = try item("k2", "KuCoin", .login, ["username": "Alex@X ", "password": "p"])
        var h = health([a, b])
        #expect(h["k1"]?.level == .warning && h["k1"]?.reasons == [.oldPassword(months: 26), .duplicate(copies: 1)])
        #expect(h.duplicates == [["k1", "k2"]] && h.items(with: .reused).isEmpty)
        h = health([a, b, try item("k3", "Binance", .login, ["username": "alex@x", "password": "p"])])
        #expect(h["k1"]?.reasons == [.reused(others: 1), .oldPassword(months: 26), .duplicate(copies: 1)])
        #expect(h.reused(with: "k1") == ["k3"] && h.reused(with: "k3") == ["k1", "k2"])
    }

    @Test func copiesAreToldByBrand() throws {
        // The case that started the merge on the desktop.
        let a = try item("s", "second icloud", .login, ["username": "me@icloud.com", "password": "1"])
        let b = try item("a", "appleid.icloud.com", .login, ["username": "me@icloud.com", "password": "2"], uris: ["https://appleid.apple.com"])
        let c = try item("n", "Netflix", .login, ["username": "me@icloud.com", "password": "3"], uris: ["netflix.com"])
        let h = health([a, b, c])
        #expect(h.copies(of: "s") == ["a"] && h.copies(of: "a") == ["s"] && h.copies(of: "n").isEmpty)
    }

    @Test func withoutALoginThePasswordMustBeTheSame() throws {
        let x = try item("x", "GitHub", .login, ["password": "1"]), y = try item("y", "github", .login, ["password": "2"])
        #expect(health([x, y]).duplicates.isEmpty)
        let z = try item("z", "github", .login, ["password": "1"])
        #expect(health([x, y, z]).duplicates == [["x", "z"]])
    }

    /// `a` and `c` meet only through `b`.
    @Test func aGroupHoldsTheCopiesOfCopies() throws {
        let a = try item("a", "one", .login, ["username": "me"], uris: ["https://alpha.com"])
        let b = try item("b", "two", .login, ["username": "me"], uris: ["https://alpha.com", "https://beta.com"])
        let c = try item("c", "three", .login, ["username": "me"], uris: ["https://beta.com"])
        let h = health([a, b, c])
        #expect(h.copies(of: "a") == ["b"] && h.mergeGroup(of: "a") == ["a", "b", "c"] && h.duplicates == [["a", "b", "c"]])
        #expect(h.mergeGroup(of: "c") == ["c", "b", "a"])
    }

    @Test func brandsAreTheHostsOwnNameWithoutItsZone() {
        #expect(VaultHealth.brand(ofHost: "appleid.icloud.com") == "icloud" && VaultHealth.brand(ofHost: "www.bbc.co.uk:443") == "bbc")
        #expect(VaultHealth.brand(ofHost: "localhost") == nil && VaultHealth.brand(ofHost: "10.0.0.1") == nil)
        #expect(VaultHealth.host("github.com/login") == "github.com" && VaultHealth.host("androidapp://com.foo.bar") == "com.foo.bar")
        #expect(VaultHealth.host("not an address") == nil)
    }

    @Test func aPluginsServiceItemIsNotCounted() throws {
        let hidden = CustomField(kind: .text, name: "kw-hidden", value: "plugin")
        let h = health([try item("a", "A", .login, ["username": "1", "password": "p"]), try item("b", "B", .login, ["username": "2", "password": "p"], fields: [hidden])])
        #expect(h["b"] == nil && h["a"]?.reasons == [.passwordOnly])
    }

    /// From the web client; the desktop never had it, so it moves no level.
    @Test func weakPasswordsAreAListOfTheirOwn() throws {
        for weak in ["", "1", "123456789012", "aaaaaaaaaaaaaaaaaaaa", "abcdefghijklmnop", "kT7!q"] { #expect(PasswordStrength(weak) == .weak, "\(weak)") }
        #expect(PasswordStrength("J9H]}N<bk%wIT2T$") == .strong)
        let h = health([try item("a", "A", .login, ["username": "1", "password": "123456"]), try item("b", "B", .login, ["username": "2"])])
        #expect(h.weak == ["a"] && h["a"]?.level == .unknown)
    }

    @Test func nothingOfASecretIsInTheReport() throws {
        let h = health([try item("a", "A", .login, ["username": "1", "password": "hunter2"]), try item("b", "B", .login, ["username": "2", "password": "hunter2"])])
        var out = ""
        dump(h, to: &out)
        #expect(!out.contains("hunter2") && out.contains("reused"))
    }

    @Test func aLargeVaultIsReadInOnePass() throws {
        let one = try item("x", "Site", .login, ["username": "me", "password": "p"])
        let many = (0..<3000).map { at in Item(id: "\(at)", kind: .login, name: "Site \(at) long", subtitle: "me", sites: [SavedSite("https://site\(at).com")], organizationID: nil, folderID: nil, collectionIDs: [], isFavorite: false,
                                               isTrashed: false, needsReprompt: false, canEdit: true, canViewPassword: true, hasTOTP: false, hasPasskey: false, changed: "", record: one.record) }
        let start = ContinuousClock.now
        #expect(health(many).count(.critical) == 3000)
        #expect(ContinuousClock.now - start < .seconds(20))
    }
}
