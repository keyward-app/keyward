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

    /// Whose rules were in a lost list is not known, so everybody is asked every time until it is their own again.
    @Test func aLostListIsStrictForEveryAccountOnce() {
        var stored: Any? = 7
        for id in ["u", "v", "w"] {
            var kept = KeptRules(stored: stored)
            #expect(kept.take(for: account(id)) == Data(), "\(id)")
            stored = kept.stored
        }
        var kept = KeptRules(stored: stored)
        #expect(kept.take(for: account("u")) == nil, "taken already")
    }

    @Test func leavingWithoutARuleDoesNotEraseALostList() {
        var kept = KeptRules(stored: 7)
        kept.keep(nil, of: account("u"))
        var read = KeptRules(stored: kept.stored)
        #expect(read.take(for: account("v")) == Data())
        #expect(read.take(for: account("u")) == nil, "it was here, and had none")
    }

    @Test func aRuleSetAfterALostListIsTheOneThatComesBack() {
        let off = Data(#"{"isOn":false,"pause":300}"#.utf8)
        var stored: Any? = 7
        for back in [Data(), off, off] {
            var kept = KeptRules(stored: stored)
            #expect(kept.take(for: account("u")) == back)
            kept.keep(off, of: account("u"))
            stored = kept.stored
        }
        var kept = KeptRules(stored: stored)
        #expect(kept.take(for: account("v")) == Data(), "and nobody else is let off by it")
    }

    @Test func aBrokenNoteOfALostListLetsNobodyOff() {
        var kept = KeptRules(stored: ["lost": 7])
        #expect(kept.take(for: account("u")) == Data())
        #expect(kept.take(for: account("v")) == Data())
    }

    @Test func namesNobody() {
        var kept = KeptRules(stored: nil)
        kept.keep(rule, of: account("user-1"))
        #expect(!"\(kept.stored ?? [:])".contains("user-1") && !"\(kept.stored ?? [:])".contains("bitwarden"))
    }

    @Test func aListErasedOrChangedFromOutsideIsLost() {
        var kept = KeptRules(stored: nil)
        #expect(kept.witness == nil)
        kept.keep(rule, of: account("u"))
        kept.keep(rule, of: account("v"))
        var other = kept
        _ = other.take(for: account("v"))
        for stored in [nil, other.stored, [:]] {
            var read = KeptRules(stored: stored, witness: kept.witness)
            #expect(read.take(for: account("v")) == Data())
        }
        var same = KeptRules(stored: kept.stored, witness: kept.witness)
        #expect(same.take(for: account("v")) == rule)
        #expect(same.take(for: account("w")) == nil)
        var old = KeptRules(stored: kept.stored, witness: nil), none = KeptRules(stored: nil, witness: nil)
        #expect(old.take(for: account("v")) == rule && none.take(for: account("v")) == nil)
    }

    @Test func aLostListHasAWitnessToo() {
        var lost = KeptRules(stored: 7)
        #expect(lost.take(for: account("u")) == Data())
        var read = KeptRules(stored: lost.stored, witness: lost.witness)
        #expect(read.take(for: account("u")) == nil && read.take(for: account("v")) == Data())
    }
}
