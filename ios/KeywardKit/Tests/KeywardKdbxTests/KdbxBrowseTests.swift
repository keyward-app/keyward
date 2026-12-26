import Foundation
import Testing
@testable import KeywardKdbx

private func entry(_ id: String, title: String? = nil, username: String? = nil, url: String? = nil, group: String = "",
                   trash: Bool = false, tags: [String] = []) -> KdbxEntry {
    KdbxEntry(id: id, title: title, username: username, url: url, group: group, inRecycleBin: trash, hasPassword: true,
              hasTOTP: false, hasPasskey: false, tags: tags, expires: nil, modified: nil, attachments: [])
}

@Suite struct KdbxBrowseTests {
    private static let all = [
        entry("1", title: "Почта", username: "anna@example.com", url: "https://mail.example.com", group: "", tags: ["личное"]),
        entry("2", title: "Сервер", username: "root", group: "Работа/Серверы", tags: ["ssh", "prod"]),
        entry("3", title: "Бухгалтерия", username: "ivan", group: "Работа"),
        entry("4", title: "Старый", group: "Корзина", trash: true),
        entry("5", title: nil, username: "ghost", group: "Работа/Серверы"),
    ]

    @Test(arguments: [
        ("", ["1", "3", "5", "2"]),
        ("   ", ["1", "3", "5", "2"]),
        ("почта", ["1"]),
        ("ПОЧТА", ["1"]),
        ("ANNA", ["1"]),
        ("mail.example", ["1"]),
        ("серверы", ["5", "2"]),
        ("prod", ["2"]),
        ("ssh prod", ["2"]),
        ("ssh anna", []),
        ("старый", []),
        ("нет такого", []),
    ])
    func searchFindsInTitleUserUrlGroupAndTags(query: String, ids: [String]) {
        let listing = KdbxBrowse.listing(Self.all.filter { !$0.inRecycleBin }, query: query)
        #expect(listing.sections.flatMap(\.entries).map(\.id).sorted() == ids.sorted())
    }

    @Test func rootEntriesComeFirstThenGroupsByPath() {
        let titles = KdbxBrowse.listing(Self.all, query: "").sections.map(\.title)
        #expect(titles == ["", "Работа", "Работа/Серверы"])
    }

    @Test func entriesInAGroupAreSortedByTitleWithUntitledFirst() {
        let section = KdbxBrowse.listing(Self.all, query: "").sections.last
        #expect(section?.entries.map(\.id) == ["5", "2"])
    }

    @Test func recycleBinIsLeftOutOfSectionsAndListedApart() {
        let listing = KdbxBrowse.listing(Self.all, query: "")
        #expect(listing.sections.flatMap(\.entries).allSatisfy { !$0.inRecycleBin })
        #expect(listing.trash.map(\.id) == ["4"])
    }

    @Test func searchAlsoFiltersTheRecycleBin() {
        #expect(KdbxBrowse.listing(Self.all, query: "старый").trash.map(\.id) == ["4"])
        #expect(KdbxBrowse.listing(Self.all, query: "почта").trash.isEmpty)
    }

    @Test func emptyFileGivesEmptyListing() {
        let listing = KdbxBrowse.listing([], query: "")
        #expect(listing.sections.isEmpty && listing.trash.isEmpty)
    }

    @Test(arguments: [
        ("", true, nil),
        ("", false, Data()),
        ("pw", true, Data("pw".utf8)),
        ("pw", false, Data("pw".utf8)),
        (" ", true, Data(" ".utf8)),
    ] as [(String, Bool, Data?)])
    func emptyPasswordWithKeyFileMeansNoPasswordComponent(typed: String, keyFile: Bool, expected: Data?) {
        #expect(KdbxBrowse.password(typed, hasKeyFile: keyFile) == expected)
    }

    @Test(arguments: [
        (0, true), (1, true), (KdbxLimits.maxFile, true), (KdbxLimits.maxFile + 1, false),
    ])
    func fileSizeLimitIsInclusive(size: Int, fits: Bool) {
        #expect(KdbxLimits.fits(size) == fits)
    }

    @Test(arguments: [
        (KdbxError.WrongCredentials, KdbxProblem.wrongCredentials),
        (.KeyFile(message: "x"), .badKeyFile),
        (.NotAKeePassFile, .notKeePass),
        (.UnsupportedVersion, .unsupportedVersion),
        (.Damaged(message: "x"), .damaged),
        (.KdfTooExpensive(required: 2, limit: 1), .tooMuchMemory),
        (.AttachmentTooLarge(size: 2, limit: 1), .attachmentTooLarge),
        (.TotpUnreadable(message: "x"), .totpUnreadable),
    ])
    func everyEngineErrorHasAProblem(error: KdbxError, problem: KdbxProblem) {
        #expect(KdbxProblem(error) == problem)
    }

    @Test func unknownErrorsAreUnreadable() {
        #expect(KdbxProblem(CocoaError(.fileReadNoPermission)) == .unreadable)
    }

    @Test func realFileWithWrongPasswordGivesWrongCredentials() throws {
        let url = try #require(Bundle.module.url(forResource: "generated_full.kdbx", withExtension: nil, subdirectory: "Fixtures"))
        let data = try Data(contentsOf: url)
        let problem = #expect(throws: KdbxProblem.self) { try KdbxBrowse.open(data: data, password: "nope", keyFile: nil) }
        #expect(problem == .wrongCredentials)
    }

    @Test func realFileOpensWithPasswordAndListsEntries() throws {
        let url = try #require(Bundle.module.url(forResource: "generated_full.kdbx", withExtension: nil, subdirectory: "Fixtures"))
        let file = try KdbxBrowse.open(data: Data(contentsOf: url), password: "pw", keyFile: nil)
        #expect(!file.entries.isEmpty)
    }

    @Test func oversizedDataIsRefusedBeforeOpening() {
        let big = Data(count: KdbxLimits.maxFile + 1)
        let problem = #expect(throws: KdbxProblem.self) { try KdbxBrowse.open(data: big, password: "pw", keyFile: nil) }
        #expect(problem == .tooBig)
    }
}
