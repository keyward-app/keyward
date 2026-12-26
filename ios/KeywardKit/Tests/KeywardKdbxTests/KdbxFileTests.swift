import Foundation
import Testing
@testable import KeywardKdbx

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
