import Foundation
import Testing
@testable import KeywardKit

@Suite struct KeptRulesTests {
    private let rule = Data(#"{"isOn":true,"pause":0}"#.utf8)
    private func account(_ id: String, _ server: Server = .us) -> Account {
        Account(id: id, email: "a@b.c", server: server, kdf: .pbkdf2(iterations: 1), protectedKey: "", privateKey: nil)
    }

    @Test func comesBackOnceToTheSameAccount() {
        var kept = KeptRules(stored: nil)
        kept.keep(rule, of: account("u"))
        var read = KeptRules(stored: kept.stored)
        #expect(read.take(for: account("u")) == rule)
        #expect(read.take(for: account("u")) == nil)
        #expect(read.stored == nil)
    }

    @Test func isNotForAnotherAccountOrServer() {
        var kept = KeptRules(stored: nil)
        kept.keep(rule, of: account("u"))
        #expect(kept.take(for: account("v")) == nil)
        #expect(kept.take(for: account("u", .eu)) == nil)
        #expect(kept.take(for: account("u")) == rule)
    }

    @Test func nothingSetLeavesNothing() {
        var kept = KeptRules(stored: nil)
        kept.keep(nil, of: account("u"))
        #expect(kept.stored == nil)
        kept.keep(rule, of: account("u"))
        kept.keep(nil, of: account("u"))
        #expect(kept.stored == nil)
    }

    /// Nothing unreadable may come back as "never set": that would be off.
    @Test func whatCannotBeReadComesBackAsUnreadable() {
        var kept = KeptRules(stored: nil)
        kept.keep("on", of: account("u"))
        #expect(kept.take(for: account("u")) == Data())
        var broken = KeptRules(stored: 7)
        #expect(broken.take(for: account("u")) == Data())
    }

    @Test func namesNobody() {
        var kept = KeptRules(stored: nil)
        kept.keep(rule, of: account("user-1"))
        #expect(!"\(kept.stored ?? [:])".contains("user-1") && !"\(kept.stored ?? [:])".contains("bitwarden"))
    }
}
