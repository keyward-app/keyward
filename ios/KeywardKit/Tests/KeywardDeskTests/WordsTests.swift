#if os(macOS)
import Foundation
import Testing
@testable import KeywardDesk
@testable import KeywardFill
@testable import KeywardKit

@Suite struct WordsTests {
    private static let fill: [FillError] = [.noAccess, .excluded, .noSuchField, .passwordHidden, .needsReprompt, .nothingToType, .noTarget, .noLoginForm, .targetChanged, .keyboard]
    private static let merge: [MergeError] = [.nothingToMerge, .itemTwice, .onlyLogins, .inTrash("a"), .readOnly("a"), .passwordHidden("a"), .unreadable("a"), .unnamedField("a"), .fieldNamedTwice("f"),
                                              .foreignTake, .slotTwice, .needsName, .nameTwice, .nameTaken("f"), .fieldGone, .wouldOverwrite(.notes), .changedSince, .filesCannotMove, .fileTooLarge, .notConfirmed]

    @Test func everyRefusalOfAFillHasWordsOfItsOwn() {
        #expect(Set(Self.fill.map(\.title.key)).count == Self.fill.count && Set(Self.fill.map(\.text.key)).count == Self.fill.count)
    }

    @Test func aMergeNamesTheItemAndNotItsId() {
        #expect(MergeError.readOnly("a").words { $0 == "a" ? "Mail" : "?" }.args == ["Mail"])
        #expect(MergeError.nameTaken("Token").words { _ in "?" }.args == ["Token"])
    }

    @Test func everythingIsSaidInRussianToo() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../Resources/Localizable.xcstrings")
        struct Catalogue: Decodable { let strings: [String: Entry] }
        struct Entry: Decodable { let localizations: [String: Local]? }
        struct Local: Decodable { let stringUnit: Unit? }
        struct Unit: Decodable { let value: String }
        let strings = try JSONDecoder().decode(Catalogue.self, from: Data(contentsOf: file)).strings
        let health = VaultHealth([entry("a"), entry("b"), entry("a2", .login, ["username": "me", "password": "tidal-Copper-94-lantern"])])
        var words = Self.fill.flatMap { [$0.title, $0.text] } + Self.merge.map { $0.words { $0 } } + SecurityReason.allCases.flatMap { [$0.title, $0.short, $0.note] }
        words += [FillMode.both, .username, .password, .totp, .card].compactMap(\.words) + [HotKeyError.taken, .takenBySystem, .failed(1)].map(\.words)
        words += [MergeSlot.username, .password, .totp, .notes].compactMap(\.words) + health.lines(for: "a").map(\.words)
        words += ["Copies of this item: %@", "The card has expired", "The card expires this month", "Months until the card expires: %@", "Months without a new password: %@", "The password looks easy to guess"].map { Words($0) }
        for word in words {
            let said = strings[word.key]?.localizations?["ru"]?.stringUnit?.value
            #expect(said != nil, "\(word.key)")
            #expect(said.map { $0.components(separatedBy: "%").count } == word.key.components(separatedBy: "%").count, "\(word.key)")
        }
    }
}

@MainActor @Suite struct HotKeyTextTests {
    @Test func itIsWrittenAsInTheMenus() {
        #expect(HotKey.fill.text { _ in "l" } == "⇧⌘L")
        #expect(HotKey(keyCode: 49, [.control, .option, .command]).text { _ in nil } == "⌃⌥⌘␣")
        #expect(HotKey(keyCode: 200, [.command]).text { _ in nil } == "⌘№200")
        #expect(HotKey.letter(37) != nil)
    }

    @Test func itIsKeptAndReadBack() {
        #expect(HotKey(stored: HotKey.fill.stored) == .fill)
        #expect(HotKey(stored: "") == nil && HotKey(stored: "x+1") == nil)
    }

    @Test func whatPeopleTypeOrUseEverywhereIsRefused() {
        #expect(HotKey.fill.isUsable && HotKey(keyCode: 8, [.command, .option]).isUsable && HotKey(keyCode: 96, []).isUsable)
        #expect(!HotKey(keyCode: 8, .command).isUsable && !HotKey(keyCode: 8, .shift).isUsable && !HotKey(keyCode: 8, []).isUsable)
    }
}
#endif
