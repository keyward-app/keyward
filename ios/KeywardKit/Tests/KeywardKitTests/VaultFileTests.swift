import Foundation
import Testing
@testable import KeywardKit

@Suite struct VaultFileTests {
    private func snapshot() throws -> Snapshot {
        let ring = KeyRing(user: try .generate(), profile: [:])
        var login = ItemDraft(new: .login)
        login.name = "GitHub"
        login.notes = "a \"note\"\nof two lines"
        login.values = ["username": "me", "password": "p,w", "totp": "GEZDGNBV"]
        login.sites = ["https://github.com", SavedSite("https://gist.github.com", match: 3)]
        login.fields = [CustomField(kind: .hidden, name: "pin", value: "1")]
        login.favorite = true
        login.folderID = "f"
        login.passwordHistory = [("before", "2026-01-01T00:00:00.000Z")]
        login.passkeys = [try #require(Passkey(record: ["credentialId": "c", "rpId": "github.com", "keyValue": "AQID", "counter": "0", "discoverable": "true"]) { $0 })]
        var card = ItemDraft(new: .card)
        card.name = "Card"
        card.values = ["number": "4242", "code": "123"]
        let items = try [login, card].enumerated().map { at, draft in
            var raw = try draft.body(ring: ring, ownKey: true)
            raw["id"] = .string("i\(at)")
            return try #require(Item(raw: raw, ring: ring))
        }
        return Snapshot(items: items, folders: [.init(id: "f", name: "Work", organizationID: nil, readOnly: false)], collections: [], organizations: [], unreadable: 0, foldersAreShared: false)
    }

    @Test func aMoveIsSeenBeforeTheServerKnows() throws {
        let vault = try snapshot(), id = vault.items[0].id
        let moved = vault.replacing { $0.id == id ? $0.placed(in: nil).thrownAway() : $0 }
        #expect(moved.items.map(\.id) == vault.items.map(\.id) && moved.folders == vault.folders)
        #expect(moved.items[0].isTrashed && moved.items[0].folderID == nil && !moved.items[1].isTrashed)
        #expect(vault.items[0].placed(in: "g").named("New").folderID == "g" && vault.items[0].named("New").name == "New")
    }

    @Test(arguments: [nil, "file password"]) func whatIsWrittenIsReadBack(password: String?) throws {
        let vault = try snapshot(), data = try VaultFile.write(vault, password: password)
        if password != nil { #expect(!String(decoding: data, as: UTF8.self).contains("GitHub"), "nothing in the clear") }
        let read = try VaultFile.read(data, password: password)
        let login = try #require(read.first { $0.draft.kind == .login })
        #expect(read.count == 2 && login.folder == "Work" && login.draft.favorite)
        #expect(login.draft.values == ["username": "me", "password": "p,w", "totp": "GEZDGNBV"])
        #expect(login.draft.sites == [SavedSite("https://github.com"), SavedSite("https://gist.github.com", match: 3)] && login.draft.notes.contains("two lines"))
        #expect(login.draft.fields.map(\.value) == ["1"] && login.draft.passkeys.map(\.rpID) == ["github.com"])
        #expect(login.draft.passwordHistory.map(\.password) == ["before"])
        #expect(VaultFile.new(read, in: vault).isEmpty, "the same file again adds nothing")
    }

    @Test func aTableIsReadBack() throws {
        let vault = try snapshot(), text = String(decoding: VaultFile.writeTable(vault), as: UTF8.self)
        #expect(text.hasPrefix("folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password,login_totp\n"))
        #expect(!text.contains("before") && !text.contains("fido"), "no old passwords and no passkeys")
        let read = try VaultFile.read(Data(text.utf8)), login = try #require(read.first { $0.draft.kind == .login })
        #expect(read.count == 2 && login.folder == "Work" && login.draft.favorite)
        #expect(login.draft.values == ["username": "me", "password": "p,w", "totp": "GEZDGNBV"])
        #expect(login.draft.sites.map(\.text) == ["https://github.com", "https://gist.github.com"] && login.draft.notes.contains("two lines"))
        #expect(login.draft.fields.map(\.value) == ["1"])
    }

    /// The rows the old client writes: `crates/vault/src/export.rs`.
    @Test func aTableOfTheOldClientIsReadWhole() throws {
        let text = "folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password,login_totp\n"
            + "Work,1,login,Site,,\"api: a key\nb: 2\nmore\",1,\"https://a.example,https://b.example\",me,\"p,w\"\"d\",JBSWY3DP\n,,card,a card,,,0,,,,\n,,identity,me,,,0,,,,\n,,login,x,,,0,,,\"=\"\"\u{301}\",\n"
        let read = try VaultFile.read(Data(text.utf8)).map(\.draft)
        #expect(read.map(\.kind) == [.login, .card, .identity, .login] && read[0].reprompt && !read[1].reprompt)
        #expect(read[0].fields.map(\.name) == ["api", "b"] && read[0].fields.map(\.value) == ["a key", "2\nmore"])
        #expect(read[0].values["password"] == "p,w\"d" && read[3].values["password"] == "=\"\u{301}")
    }

    @Test func ownTableReadAgainAddsNothing() throws {
        let vault = try snapshot()
        #expect(try VaultFile.new(VaultFile.read(VaultFile.writeTable(vault)), in: vault).isEmpty)
    }

    @Test(arguments: ["\u{2028}", "\u{2029}", "\u{85}", "\u{0b}", "\u{0c}", "\r", "\n", "\r\n"]) func everyLineBreakStaysInItsCell(sign: String) throws {
        let ring = KeyRing(user: try .generate(), profile: [:])
        var draft = ItemDraft(new: .login)
        draft.name = "a\(sign)b"
        draft.values = ["username": "me", "password": "p\(sign)w"]
        var raw = try draft.body(ring: ring, ownKey: true)
        raw["id"] = "i"
        let vault = Snapshot(items: [try #require(Item(raw: raw, ring: ring))], folders: [], collections: [], organizations: [], unreadable: 0, foldersAreShared: false)
        let read = try VaultFile.read(VaultFile.writeTable(vault))
        #expect(read.count == 1 && read.first?.draft.name == "a\(sign)b" && read.first?.draft.values["password"] == "p\(sign)w")
    }

    @Test(arguments: ["card", "identity", "note"]) func aPasswordUnderAnyTypeIsKept(type: String) throws {
        let read = try VaultFile.read(Data("type,name,username,password,totp\n\(type),x,me,secret,ABC\n\(type),y,,,\n".utf8)).map(\.draft)
        #expect(read.first?.kind == .login && read.first?.values == ["username": "me", "password": "secret", "totp": "ABC"])
        #expect(read.last?.kind != .login)
    }

    @Test func aLockedFileSaysWhatItNeeds() throws {
        let data = try VaultFile.write(snapshot(), password: "right")
        #expect(throws: VaultFile.Problem.needsPassword) { try VaultFile.read(data) }
        #expect(throws: VaultFile.Problem.wrongPassword) { try VaultFile.read(data, password: "wrong") }
        #expect(throws: VaultFile.Problem.lockedToAccount) { try VaultFile.read(Data(#"{"encrypted":true,"items":[]}"#.utf8)) }
        for text in ["", "hello", "[]", "{}", "a,b\n1,2"] { #expect(throws: VaultFile.Problem.unknown) { try VaultFile.read(Data(text.utf8)) } }
    }

    @Test func tablesOfOtherManagersAreRead() throws {
        let chrome = "name,url,username,password,note\r\nexample.com,https://example.com/login,me,\"a,\"\"b\",hi\r\n"
        let one = try #require(VaultFile.read(Data(chrome.utf8)).first?.draft)
        #expect(one.name == "example.com" && one.values["password"] == "a,\"b" && one.sites == ["https://example.com/login"] && one.notes == "hi")
        let apple = "Title,URL,Username,Password,Notes,OTPAuth\nSite (me),https://site.com/,me,pw,,otpauth://totp/x?secret=ABC\n"
        #expect(try VaultFile.read(Data(apple.utf8)).first?.draft.values["totp"] == "otpauth://totp/x?secret=ABC")
        let own = "folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password,login_totp\nWork,1,note,N,\"x\ny\",,0,,,,\n"
        let note = try #require(VaultFile.read(Data(own.utf8)).first)
        #expect(note.draft.kind == .note && note.folder == "Work" && note.draft.notes == "x\ny" && note.draft.favorite)
    }
}
