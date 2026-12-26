import Foundation
import Testing
@testable import KeywardKdbx
@testable import KeywardKit

private func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

private let demopass = Data("demopass".utf8)

@Suite struct KdbxFileTests {
    @Test(arguments: [
        ("test_db_kdb_with_password.kdb", "foobar"),
        ("test_db_with_password.kdbx", "demopass"),
        ("test_db_kdbx3_with_attachments.kdbx", "demopass"),
        ("test_db_kdbx4_with_password_argon2.kdbx", "demopass"),
    ])
    func opensWithPassword(name: String, password: String) throws {
        let file = try KdbxFile.open(data: fixture(name), password: Data(password.utf8))
        #expect(!file.entries.isEmpty)
    }

    @Test func passwordIsReturnedAsBytes() throws {
        let file = try KdbxFile.open(data: fixture("test_db_kdbx4_with_password_argon2.kdbx"), password: demopass)
        #expect(try file.entries.contains { try file.password(for: $0.id)?.isEmpty == false })
    }

    @Test func opensWithKeyFileAndPassword() throws {
        let file = try KdbxFile.open(data: fixture("test_db_kdbx4_with_keyfile_v2.kdbx"), password: demopass,
                                     keyFile: fixture("test_db_kdbx4_with_keyfile_v2.keyx"))
        #expect(!file.entries.isEmpty)
    }

    @Test func wrongPasswordThrowsWrongCredentials() throws {
        let data = try fixture("test_db_kdbx4_with_password_argon2.kdbx")
        #expect(throws: KdbxError.WrongCredentials) { try KdbxFile.open(data: data, password: Data("nope".utf8)) }
    }

    @Test func missingKeyFileThrowsWrongCredentials() throws {
        let data = try fixture("test_db_kdbx4_with_keyfile_v2.kdbx")
        #expect(throws: KdbxError.WrongCredentials) { try KdbxFile.open(data: data, password: demopass) }
    }

    @Test func garbageThrowsNotAKeePassFile() throws {
        let data = try fixture("broken_random_data.kdbx")
        #expect(throws: KdbxError.NotAKeePassFile) { try KdbxFile.open(data: data, password: demopass) }
    }

    @Test func kdfAboveMaxMemoryThrowsWithNumbers() throws {
        let data = try fixture("test_db_kdbx4_with_password_argon2.kdbx")
        let required = try #require(header(bytes: data).memoryBytes)
        do {
            _ = try KdbxFile.open(data: data, password: demopass, maxMemory: required - 1)
            Issue.record("opened")
        } catch let KdbxError.KdfTooExpensive(r, limit) {
            #expect(r == required && limit == required - 1)
        }
        #expect(throws: Never.self) { try KdbxFile.open(data: data, password: demopass, maxMemory: required) }
    }

    @Test func recycleBinFlagIsSet() throws {
        let file = try KdbxFile.open(data: fixture("test_db_kdbx4_with_password_deleted_entry.kdbx"), password: demopass)
        #expect(file.entries.contains { $0.inRecycleBin })
        #expect(file.entries.contains { !$0.inRecycleBin })
    }

    @Test func nestedGroupIsJoinedWithSlashAndRootOmitted() throws {
        let file = try KdbxFile.open(data: fixture("test_db_with_password.kdbx"), password: demopass)
        let groups = Set(file.entries.map(\.group))
        #expect(groups.contains { $0.contains("/") }, "\(groups)")
        #expect(groups.contains("General"), "\(groups)")
    }

    @Test func headerDescribesKdf() throws {
        let h = try header(bytes: fixture("test_db_kdbx4_with_password_argon2.kdbx"))
        #expect(h.version == .kdbx4)
        #expect(h.kdfKind == .argon2d)
        #expect(h.memoryBytes != nil)
    }

    @Test func unknownIdHasNoPassword() throws {
        let file = try KdbxFile.open(data: fixture("test_db_with_password.kdbx"), password: demopass)
        #expect(try file.password(for: "nope") == nil)
    }

}

private func uuid(_ n: Int) -> String { String(format: "00000000-0000-0000-0000-%012x", n) }
private func text(_ d: Data?) -> String? { d.map { String(decoding: $0, as: UTF8.self) } }

@Suite struct KdbxWholeEntryTests {
    private func open() throws -> KdbxFile {
        try KdbxFile.open(data: fixture("generated_full.kdbx"), password: Data("pw".utf8))
    }

    @Test func listCarriesNonSecretFacts() throws {
        let file = try open()
        let e = try #require(file.entries.first { $0.id == uuid(1) })
        #expect(e.group == "Работа/Серверы/Продакшн")
        #expect(e.hasPassword && e.hasTOTP && !e.hasPasskey)
        #expect(e.tags == ["a", "б"])
        #expect(e.expires == Date(timeIntervalSince1970: 1893553445))
        #expect(e.modified == Date(timeIntervalSince1970: 1714979289))
        #expect(e.attachments.map(\.name) == ["a.txt", "b.bin", "big.bin", "c.bin", "d.bin", "e.bin"])
        #expect(e.attachments.first { $0.name == "big.bin" }?.size == 1000)
        let bare = try #require(file.entries.first { $0.id == uuid(10) })
        #expect(bare.expires == nil && !bare.hasPassword && !bare.hasTOTP)
        #expect(try #require(file.entries.first { $0.id == uuid(5) }).hasPasskey)
    }

    @Test func secretsComeByIdAsBytes() throws {
        let file = try open()
        #expect(text(try file.notes(for: uuid(1))) == "заметка")
        #expect(try file.fields(for: uuid(1)) == [KdbxField(name: "Регион", protected: false), KdbxField(name: "Токен", protected: true)])
        #expect(text(try file.fieldValue(for: uuid(1), name: "Токен")) == "tok-secret")
        #expect(try file.fieldValue(for: uuid(5), name: "KPEX_PASSKEY_PRIVATE_KEY_PEM") == nil)
        #expect(try file.fields(for: uuid(5)).map(\.name) == ["Plain"])
        #expect(try file.fields(for: "nope").isEmpty)
    }

    @Test func attachmentRespectsLimit() throws {
        let file = try open()
        #expect(try file.attachment(for: uuid(1), name: "a.txt", maxBytes: 5) == Data("hello".utf8))
        #expect(throws: KdbxError.AttachmentTooLarge(size: 5, limit: 4)) {
            try file.attachment(for: uuid(1), name: "a.txt", maxBytes: 4)
        }
        #expect(try file.attachment(for: uuid(1), name: "none", maxBytes: 9) == nil)
    }

    @Test func totpUriFeedsTheExistingTotpType() throws {
        let file = try open()
        for (n, steam, digits) in [(1, false, 6), (2, false, 6), (3, true, 5)] {
            let uri = try #require(try file.totpURI(for: uuid(n)))
            let totp = try #require(TOTP(uri), "\(n)")
            #expect(totp.steam == steam && totp.digits == digits && totp.period == 30)
        }
        #expect(try file.totpURI(for: uuid(10)) == nil)
        #expect(throws: KdbxError.self) { try file.totpURI(for: uuid(4)) }
        #expect(try #require(file.entries.first { $0.id == uuid(4) }).hasTOTP)
    }

    @Test func referencesAreExpandedAndLoopsStayRaw() throws {
        let file = try open()
        #expect(file.entries.first { $0.id == uuid(6) }?.title == "Сервер")
        #expect(text(try file.password(for: uuid(6))) == "пароль-1")
        #expect(text(try file.password(for: uuid(8)))?.hasPrefix("{REF:P@I:") == true)
    }
}
