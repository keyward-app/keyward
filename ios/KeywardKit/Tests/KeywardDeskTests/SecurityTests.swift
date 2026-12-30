#if os(macOS)
import Foundation
import Testing
@testable import KeywardDesk
@testable import KeywardKit

@Suite struct SecurityTests {
    private let now = Date(timeIntervalSince1970: 1_790_000_000) // 2026-09-21

    private func login(_ id: String, _ user: String, _ password: String, more: JSON = [:]) -> Item { entry(id, .login, ["username": user, "password": password], more: more) }
    private var items: [Item] {
        [login("Zoo", "a", "Vq8-river-stone-9"), login("Bank", "b", "harbor-Lamp-20-x"), login("Air", "c", "Vq8-river-stone-9"), login("Cafe", "d", "harbor-Lamp-20-x"),
         login("GitLab", "dev", "k2N!paperplane77"), login("gitlab.com", "dev", "k2N!paperplane78"), login("Weak", "e", "qwerty"),
         entry("Old card", .card, ["expMonth": "3", "expYear": "2025"]), entry("Card", .card, ["expMonth": "10", "expYear": "2026"])]
    }
    private func board(_ items: [Item], shown: [Item]? = nil) -> SecurityBoard { SecurityBoard(VaultHealth(items, now: now), shown ?? items) }

    @Test func itemsWithOnePasswordStandTogether() {
        let board = board(items)
        #expect(board.list(.reused).map(\.id) == ["Air", "Zoo", "Bank", "Cafe"] && board.count(.reused) == 4)
        #expect(board.list(.duplicates).map(\.id) == ["GitLab", "gitlab.com"])
        #expect(board.list(.expired).map(\.id) == ["Old card"] && board.list(.expiring).map(\.id) == ["Card"])
        #expect(board.list(.weak).map(\.id) == ["Weak"] && board.count(.old) == 0 && board.list(.old).isEmpty)
    }

    @Test func onlyTheItemsOfTheChosenVaultAreCounted() {
        let board = board(items, shown: items.filter { $0.id != "Zoo" })
        #expect(board.count(.reused) == 3 && board.list(.reused).map(\.id) == ["Air", "Bank", "Cafe"])
    }

    @Test func everyItemIsListedOnceEvenWithCopies() {
        let three = [login("GitLab", "dev", "one-Password-7"), login("gitlab.com", "dev", "one-Password-7"), login("Shop", "me", "one-Password-7")]
        #expect(board(three).list(.reused).map(\.id).sorted() == ["GitLab", "Shop", "gitlab.com"].sorted())
    }

    @Test func anItemSaysWhyAndWhomItConcerns() {
        let health = VaultHealth(items, now: now)
        #expect(health.lines(for: "Zoo") == [SecurityLine(reason: .reused, words: Words("Items with the same password: %@", "1"), others: ["Air"])])
        #expect(health.lines(for: "GitLab").map(\.reason) == [.duplicates] && health.lines(for: "GitLab")[0].others == ["gitlab.com"])
        #expect(health.lines(for: "Card").map(\.words) == [Words("Months until the card expires: %@", "1")])
        #expect(health.lines(for: "Weak").map(\.reason) == [.weak] && health.lines(for: "gone").isEmpty)
    }

    @Test func anItemWithSeveralReasonsIsInTheWholeOnce() {
        let twice = [login("Air", "c", "qwerty"), login("Zoo", "a", "qwerty"), login("Weak", "e", "abc123")], board = board(twice)
        #expect(board.count(.reused) == 2 && board.count(.weak) == 3)
        #expect(board.groups.map(\.reason) == [.reused, .weak] && board.groups.map { $0.items.map(\.id) } == [["Air", "Zoo"], ["Weak"]])
        #expect(self.board(items).groups.flatMap(\.items).count == Set(SecurityReason.allCases.flatMap { self.board(items).list($0) }.map(\.id)).count)
        #expect(self.board([]).groups.isEmpty)
    }

    @Test func onlyTheWeakAreAnEstimate() { #expect(SecurityReason.allCases.filter(\.isEstimate) == [.weak]) }
}
#endif
