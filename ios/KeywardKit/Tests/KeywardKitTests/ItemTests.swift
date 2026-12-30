import CryptoKit
import Foundation
import Testing
@testable import KeywardKit

@Suite struct ItemTests {
    private let key: SymmetricKeyPair
    private let ring: KeyRing

    init() throws {
        key = try .generate()
        ring = KeyRing(user: key, profile: [:])
    }

    private func login() throws -> JSON {
        [
            "id": "a1", "type": 1, "name": .string(try key.seal("GitHub")), "notes": nil, "futureField": ["kept": true],
            "revisionDate": "2026-01-01T00:00:00Z", "favorite": false,
            "login": [
                "username": .string(try key.seal("me")), "password": .string(try key.seal("old")),
                "uris": [["uri": .string(try key.seal("https://github.com")), "match": 3]],
                "fido2Credentials": [["credentialId": "opaque"]],
            ],
        ]
    }

    @Test func anEmptyCodeIsNoCode() throws {
        var raw = try login()
        #expect(try #require(Item(raw: raw, ring: ring)).hasTOTP == false)
        raw["login"]["totp"] = .string(try key.seal(""))
        #expect(try #require(Item(raw: raw, ring: ring)).hasTOTP == false)
        raw["login"]["totp"] = .string(try key.seal("GEZDGNBV"))
        #expect(try #require(Item(raw: raw, ring: ring)).hasTOTP)
    }

    /// A co-badged or reissued card is known by what its owner has written, whatever its number says.
    @Test(arguments: [("Мир", "5106210000000000", CardNetwork.mir), ("Other", "5106210000000000", .mastercard), ("", "2204310000000000", .mir)])
    func theBrandWrittenDownComesFirst(_ brand: String, _ number: String, _ network: CardNetwork) throws {
        let raw: JSON = ["id": "c1", "type": 3, "name": .string(try key.seal("Card")), "card": ["brand": .string(try key.seal(brand)), "number": .string(try key.seal(number))]]
        #expect(try #require(Item(raw: raw, ring: ring)).cardNetwork == network)
    }

    @Test func anEditKeepsWhatItDoesNotTouch() throws {
        let raw = try login()
        let item = try #require(Item(raw: raw, ring: ring))
        var draft = ItemDraft(editing: item)
        draft.name = "GitHub work"
        let body = try draft.body(ring: ring)
        #expect(body["futureField"] == raw["futureField"])
        #expect(body["login"] == raw["login"])
        #expect(body["lastKnownRevisionDate"] == "2026-01-01T00:00:00Z")
        #expect(body["name"].text.flatMap(key.open) == "GitHub work")
    }

    @Test func secretsAndPasskeysGoAway() throws {
        var raw = try login()
        func passkey(_ id: String) throws -> JSON {
            ["credentialId": .string(try key.seal(id)), "rpId": .string(try key.seal("github.com")), "keyValue": .string(try key.seal("AQID")),
             "counter": .string(try key.seal("0")), "discoverable": .string(try key.seal("true"))]
        }
        raw["login"]["totp"] = .string(try key.seal("GEZDGNBV"))
        raw["login"]["fido2Credentials"] = [try passkey("one"), try passkey("two"), ["credentialId": "opaque"]]
        let item = try #require(Item(raw: raw, ring: ring))
        #expect(item.passkeys.map(\.credentialID) == ["one", "two"])
        var draft = ItemDraft(editing: item)
        draft.values["password"] = ""
        draft.values["totp"] = ""
        draft.removedPasskeys = ["one"]
        draft.forgetsHistory = true
        let body = try draft.body(ring: ring)
        #expect(body["login"]["password"].isNull && body["login"]["totp"].isNull)
        #expect(body["passwordHistory"].array.isEmpty, "the removed password is not kept either")
        #expect(body["login"]["fido2Credentials"].array == Array(raw["login"]["fido2Credentials"].array.dropFirst()))
    }

    @Test func aSiteRuleChangesAlone() throws {
        let raw = try login()
        var draft = ItemDraft(editing: try #require(Item(raw: raw, ring: ring)))
        #expect(draft.sites == [SavedSite("https://github.com", match: 3)])
        draft.sites[0].rule = .never
        draft.sites.append(SavedSite("https://gist.github.com", match: 1))
        let sites = try draft.body(ring: ring)["login"]["uris"].array
        #expect(sites[0]["match"] == 5 && sites[0]["uri"] == raw["login"]["uris"].array[0]["uri"])
        #expect(sites[1]["match"] == 1 && sites[1]["uriChecksum"].text != nil)
    }

    @Test func aNewItemGetsAKeyOfItsOwn() throws {
        var draft = ItemDraft(new: .login)
        draft.name = "New"
        draft.values = ["password": "p"]
        var raw = try draft.body(ring: ring, ownKey: true)
        raw["id"] = "new"
        #expect(raw["name"].text.flatMap(key.open) == nil, "not the owner's key")
        let item = try #require(Item(raw: raw, ring: ring))
        #expect(item.value("password") == "p")
        var edit = ItemDraft(editing: item)
        edit.name = "Edited"
        let edited = try edit.body(ring: ring, ownKey: true)
        #expect(edited["key"] == raw["key"] && Item(raw: edited, ring: ring)?.name == "Edited")
        #expect(try draft.body(ring: ring)["key"].isNull)
    }

    @Test(arguments: [("2024.2.0", true), ("2026.6.0", true), ("2024.1.9", false), ("2023.12.1", false), ("", false), (nil, false)])
    func onlyAServerThatKeepsItemKeysGetsThem(version: String?, keeps: Bool) async {
        #expect(await BitwardenContents.keepsItemKeys { _, _, _ in ["version": JSON(version)] } == keeps)
        #expect(await !BitwardenContents.keepsItemKeys { _, _, _ in throw APIError.status(404) })
    }

    @Test func aChangedPasswordGoesToHistory() throws {
        let raw = try login()
        var draft = ItemDraft(editing: try #require(Item(raw: raw, ring: ring)))
        draft.values["password"] = "new"
        let saved = try #require(Item(raw: try draft.body(ring: ring), ring: ring))
        #expect(saved.value("password") == "new")
        #expect(saved.passwordHistory.map(\.password) == ["old"])
        #expect((saved.record as! BitwardenRecord).raw["login"]["fido2Credentials"] == raw["login"]["fido2Credentials"])
    }

    @Test func aPasskeyForTheSameUserIsReplaced() throws {
        func make(_ user: UInt8) throws -> Passkey {
            try Passkey.register(rpID: "github.com", userHandle: Data([user]), userName: "me", algorithms: [-7], verified: true).passkey
        }
        var item = try #require(Item(raw: try login(), ring: ring))
        for user in [1, 1, 2] as [UInt8] { item = try #require(Item(raw: try item.body(adding: make(user)), ring: ring)) }
        #expect(item.passkeys.map(\.userHandle) == [Data([1]), Data([2])])
        // The record that does not open is still there.
        #expect((item.record as! BitwardenRecord).raw["login"]["fido2Credentials"].array.count == 3)

        let removed = try #require(Item(raw: try item.body(removing: item.passkeys[0].credentialID), ring: ring))
        #expect(removed.passkeys.map(\.userHandle) == [Data([2])])
        #expect((removed.record as! BitwardenRecord).raw["login"]["fido2Credentials"].array.count == 2)
    }

    @Test func anEmptyNameIsRefused() {
        #expect(throws: VaultError.nameEmpty) { try ItemDraft(new: .login).body(ring: ring) }
    }

    @Test func aPINOpensOnlyItsOwnLock() throws {
        let lock = try PINLock(pin: "1234", key: key)
        #expect(try lock.open(pin: "1234").rawData() == key.rawData())
        #expect(throws: CryptoError.macMismatch) { try lock.open(pin: "1235") }
    }

    @Test(.enabled(if: SecureEnclave.isAvailable)) func aPINLockOpensOnlyWithItsOwnChip() throws {
        var lock = try PINLock(pin: "1234", key: key)
        #expect(!lock.isOld)
        lock.chip = try SecureEnclave.P256.KeyAgreement.PrivateKey().dataRepresentation
        #expect(throws: CryptoError.macMismatch) { try lock.open(pin: "1234") }
        lock.chip = nil
        #expect(lock.isOld)
        #expect(throws: CryptoError.macMismatch) { try lock.open(pin: "1234") }
    }

    @Test(.enabled(if: SecureEnclave.isAvailable)) func aPINIsNotKeptWithoutTheChipThatRefused() {
        #expect(throws: VaultError.chipRefused) { try PINLock(pin: "1234", key: key) { throw CryptoKitError.underlyingCoreCryptoError(error: -1) } }
    }

    @Test func aPassphraseHasItsWordsItsSignAndOneDigit() {
        #expect(Generator.words.count == 7776)
        var options = Generator.Passphrase()
        (options.words, options.separator) = (6, ".")
        let parts = Generator.passphrase(options).split(separator: ".").map(String.init)
        #expect(parts.count == 6 && parts.allSatisfy { $0.first!.isUppercase } && parts.count { $0.last!.isNumber } == 1)
        #expect(parts.allSatisfy { Generator.words.contains($0.filter { !$0.isNumber }.lowercased()) })
        (options.separator, options.capitals, options.digit, options.words) = (" ", false, false, 1)
        #expect(Generator.passphrase(options).split(separator: " ").count == 3, "fewer than three words are no passphrase")
    }

    @Test func generatedPasswordsHoldTheirRules() {
        var options = Generator.Password()
        options.avoidAmbiguous = true
        for _ in 0..<200 {
            let p = Generator.password(options)
            #expect(p.count == 20 && p.contains(where: \.isUppercase) && p.contains(where: \.isLowercase) && p.contains(where: \.isNumber))
            #expect(!p.contains { "IOl01".contains($0) })
        }
    }
}
