import CryptoKit
import Foundation
import Testing
@testable import KeywardKit

/// The fixture was made by keyward-server and its web client's crypto package.
@Suite struct KeywardTests {
    private let fixture: JSON
    private let account: Account
    private let backend: KeywardBackend

    init() throws {
        let url = try #require(Bundle.module.url(forResource: "keyward-account", withExtension: "json", subdirectory: "Fixtures"))
        fixture = try JSON.exact(Data(contentsOf: url))
        let server = Server(base: URL(string: "https://vault.example.com")!, kind: .keyward)
        let salt = try #require(fixture["kdf_salt"].text.flatMap { Data(base64Encoded: $0) })
        account = Account(id: fixture["sync"]["profile"]["user_id"].text!, email: fixture["email"].text!, server: server,
                          kdf: .salted(iterations: 3, memoryKiB: 65_536, parallelism: 4, salt: salt),
                          protectedKey: fixture["protected_private_key"].text!, privateKey: nil)
        backend = KeywardBackend(server: server, deviceID: "d")
    }

    private func contents() throws -> any VaultContents {
        try backend.open(fixture["sync"], key: backend.key(password: fixture["password"].text!, account: account), account: account)
    }

    private actor Sent {
        var calls: [(method: String, path: [String], body: JSON?)] = []
        func add(_ method: String, _ path: [String], _ body: JSON?) -> JSON { calls.append((method, path, body)); return .null }
    }

    @Test func theWebClientsVaultOpens() throws {
        let snapshot = try contents().snapshot
        #expect(snapshot.items.map(\.name) == ["GitHub", "Mail", "Prod DB", "Shared"])
        #expect(snapshot.unreadable == 0)
        let github = snapshot.items[0]
        #expect(github.value("password") == "old" && github.notes == "привет" && github.uris == ["https://github.com"] && github.isFavorite)
        #expect(github.organizationID == nil && github.collectionIDs.isEmpty)
        #expect(snapshot.folders.map(\.name) == ["Work"] && github.folderID == snapshot.folders[0].id)
        #expect(snapshot.collections.map(\.name) == ["Team"] && snapshot.organizations.map(\.name) == ["Acme"])
        #expect(snapshot.items[3].collectionIDs == [snapshot.collections[0].id])
        #expect(snapshot.folders(for: ItemDraft(editing: snapshot.items[3])).isEmpty)
    }

    @Test func aWrongPasswordIsRefused() {
        #expect(throws: APIError.badPassword) { try backend.key(password: "nope", account: account) }
    }

    @Test func anItemMovedByTheServerDoesNotOpen() throws {
        var sync = fixture["sync"]
        var items = sync["items"].array
        (items[0]["data_enc"], items[1]["data_enc"]) = (items[1]["data_enc"], items[0]["data_enc"])
        sync["items"] = .array(items)
        let key = try backend.key(password: fixture["password"].text!, account: account)
        #expect(try backend.open(sync, key: key, account: account).snapshot.unreadable == 2)
    }

    @Test func anUnknownTypeKeepsItsTypeAndFields() throws {
        let item = try contents().snapshot.items[2]
        #expect(item.kind == .note && item.fields.map(\.name) == ["host", "password", "port"])
        var draft = ItemDraft(editing: item)
        draft.fields[0].value = "db2.local"
        draft.fields.removeLast()
        draft.fields.append(CustomField(kind: .text, name: "owner", value: "me"))
        let payload = try draft.payload()
        #expect(payload["host"] == "db2.local" && payload["password"] == "dbpass" && payload["port"].isNull)
        #expect(payload["tags"] == ["a"] && payload["schema_version"] == 1)
        #expect(payload["fields"] == [["name": "owner", "type": "text", "value": "me"]])
    }

    @Test func anEditSendsBackWhatItDoesNotTouch() async throws {
        let contents = try contents(), item = contents.snapshot.items[0], sent = Sent()
        var draft = ItemDraft(editing: item)
        draft.values["password"] = "new"
        draft.values["totp"] = "GEZDGNBVGY3TQOJQ"
        draft.sites.append("https://gist.github.com")
        _ = try await contents.save(draft) { await sent.add($0, $1, $2) }
        let call = try #require(await sent.calls.first), body = try #require(call.body)
        #expect(call.method == "PUT" && call.path == ["items", item.id])
        let stored = try item.keyward().raw
        for name in ["meta", "favorite", "folder_id", "revision_date", "item_type", "key_version", "vault_id"] { #expect(body[name] == stored[name]) }
        var saved = stored
        saved["data_enc"] = body["data_enc"]
        var sync = fixture["sync"]
        sync["items"] = [saved]
        let key = try backend.key(password: fixture["password"].text!, account: account)
        let again = try #require(try backend.open(sync, key: key, account: account).snapshot.items.first)
        #expect(again.value("password") == "new" && again.hasTOTP && again.passwordHistory.map(\.password) == ["old"])
        #expect(again.uris == ["https://github.com", "https://gist.github.com"] && again.notes == "привет")
    }

    @Test func aPasskeyIsKeptAndReplaced() throws {
        let item = try contents().snapshot.items[0]
        let passkey = try Passkey.register(rpID: "github.com", userHandle: Data([1]), userName: "me", algorithms: [-7], verified: true).passkey
        let payload = try item.payload(adding: passkey)
        #expect(payload["passkeys"].array.compactMap { Passkey(record: $0) { $0 } } == [passkey])
        #expect(payload["password"] == "old")
        #expect(try item.payload(removing: passkey.credentialID)["password"] == "old")
    }

    @Test func theDeviceCopyHasItsOwnKey() throws {
        let key = try SymmetricKeyPair.generate()
        #expect(backend.cacheKey(key).rawData() != key.rawData())
    }

    @Test func weakKeySettingsAreRefused() {
        #expect(throws: CryptoError.kdfOutOfRange) { try Kdf.salted(iterations: 2, memoryKiB: 65_536, parallelism: 4, salt: Data(count: 16)).checked() }
        #expect(throws: CryptoError.kdfOutOfRange) { try Kdf.salted(iterations: 3, memoryKiB: 19_456, parallelism: 4, salt: Data(count: 16)).checked() }
    }

    @Test func refusalsHaveTheirOwnWords() {
        #expect(throws: APIError.conflict) { try KeywardAPI.check(409, Data(#"{"error":{"code":"conflict","message":"stale item"}}"#.utf8)) }
        // Only a refused token is worth a refresh and a repeat: a wrong password sent twice counts twice toward the lock.
        for (code, error) in [("unauthorized", APIError.unauthorized), ("invalid_credentials", .badPassword),
                              ("second_factor_required", .badTwoFactor), ("second_factor_invalid", .badTwoFactor)] {
            #expect(throws: error) { try KeywardAPI.check(401, Data(#"{"error":{"code":"\#(code)","message":"no"}}"#.utf8)) }
        }
        #expect(throws: APIError.unauthorized) { try KeywardAPI.check(401, Data()) }
        #expect(throws: APIError.refused("no")) { try KeywardAPI.check(400, Data(#"{"error":{"code":"validation_error","message":"no"}}"#.utf8)) }
    }

    @Test func anOrganizationsKeysOpenForItsOwner() async throws {
        let mine = Curve25519.KeyAgreement.PrivateKey(), key = SymmetricKey(size: .bits256)
        #expect(try KeywardCrypto.openSealed(KeywardCrypto.seal(key, to: mine.publicKey), privateKey: mine) == key)
        #expect(throws: CryptoError.macMismatch) { try KeywardCrypto.openSealed(KeywardCrypto.seal(key, to: mine.publicKey), privateKey: .init()) }

        let pair = try RSAPrivateKey.generate(), again = try RSAPrivateKey(pkcs8: pair.pkcs8())
        #expect(try EncString.encrypt(Data("key".utf8), to: pair).decrypt(with: again) == Data("key".utf8))
    }

    /// Only an optimised build ever wrote them wrong, so this says something under `swift test -c release` alone.
    @Test func lengthsOfDERAreWhatTheySay() throws {
        for (count, length) in [(0, [0]), (127, [0x7f]), (128, [0x81, 0x80]), (255, [0x81, 0xff]), (256, [0x82, 1, 0]), (1190, [0x82, 4, 0xa6]), (65_536, [0x83, 1, 0, 0])] as [(Int, [UInt8])] {
            #expect(RSAPrivateKey.der(4, Data(count: count)).prefix(1 + length.count) == Data([4] + length))
        }
        // What an organization is made with, down to the last byte of its key.
        let pair = try RSAPrivateKey.generate(), open = try pair.publicKey()
        #expect(try RSAPublicKey(spki: open).encrypt(Data("key".utf8)).count == 256)
        #expect(try open == pair.publicKey())
    }

    @Test func anAccountSavedEarlierIsBitwarden() throws {
        let old = try JSONDecoder().decode(Server.self, from: Data(#"{"base":"https://vault.example.com"}"#.utf8))
        #expect(old.kind == .bitwarden)
    }

    @Test func secretsAndPasskeysGoAway() throws {
        var new = ItemDraft(new: .login)
        new.name = "Full"
        new.values = ["password": "p", "totp": "GEZDGNBV"]
        new.passkeys = try ["one", "two"].map { id in
            try #require(Passkey(record: ["credentialId": .string(id), "rpId": "github.com", "keyValue": "AQID", "counter": "0", "discoverable": "true"]) { $0 })
        }
        let vault = KeywardContents.Place(id: "v", organizationID: "o", key: SymmetricKey(size: .bits256), keyVersion: 1, isPersonal: true, readOnly: false, sealedName: nil)
        let sealed = try KeywardCrypto.seal(new.payload().data(), key: vault.key, aad: KeywardCrypto.itemContext(vault: "v", item: "i", type: "login"))
        let item = try #require(Item(keyward: ["id": "i", "item_type": "login", "data_enc": .string(sealed)], in: vault))
        var draft = ItemDraft(editing: item)
        draft.values["password"] = ""
        draft.values["totp"] = ""
        draft.removedPasskeys = ["one"]
        draft.forgetsHistory = true
        let payload = try draft.payload()
        #expect(payload["password"].isNull && payload["totp"].isNull && payload["password_history"].array.isEmpty)
        #expect(payload["passkeys"].array.map { $0["credentialId"].text } == ["two"])
    }

    /// `KW_SERVER=http://127.0.0.1:3100 KW_EMAIL=… KW_PASSWORD=… swift test`
    @Test(.enabled(if: ProcessInfo.processInfo.environment["KW_SERVER"] != nil))
    func aLiveServerIsRecognisedReadAndWritten() async throws {
        let env = ProcessInfo.processInfo.environment
        let server = try await Server(selfHosted: env["KW_SERVER"]!).identified()
        #expect(server.kind == .keyward)
        if let other = env["KW_BITWARDEN"] { #expect(try await Server(selfHosted: other).identified().kind == .bitwarden) }
        let backend = server.backend(deviceID: UUID().uuidString.lowercased())
        await #expect(throws: APIError.badPassword) {
            try await backend.signIn(email: env["KW_EMAIL"]!, password: "nope", second: nil, newDeviceCode: nil, known: nil)
        }
        guard case .done(let entry) = try await backend.signIn(email: env["KW_EMAIL"]!, password: env["KW_PASSWORD"]!, second: nil, newDeviceCode: nil, known: nil)
        else { Issue.record("not signed in"); return }
        let token = try await backend.refresh(entry.tokens).access
        let call: Call = { try await backend.call($0, $1, $2, token: token) }
        func now() async throws -> any VaultContents { try backend.open(try await backend.sync(token: token), key: entry.key, account: entry.account) }

        var vault = try await now()
        var draft = ItemDraft(editing: try #require(vault.snapshot.items.first { $0.name == "GitHub" }))
        let stale = draft
        draft.values["password"] = "from-ios"
        _ = try await vault.save(draft, call)
        await #expect(throws: APIError.conflict) { try await vault.save(stale, call) }

        var card = ItemDraft(new: .card)
        card.name = "Visa"
        card.values = ["cardholderName": "ME", "number": "4111111111111111"]
        let id = try await vault.save(card, call)
        try await vault.createFolder("iOS folder", call)
        vault = try await now()
        #expect(vault.snapshot.items.first { $0.id == id }?.value("cardholderName") == "ME")
        let folder = try #require(vault.snapshot.folders.first { $0.name == "iOS folder" })
        try await vault.renameFolder(folder.id, to: "Renamed", call)

        var shared = ItemDraft(new: .login, organizationID: vault.snapshot.collections[0].organizationID, collectionIDs: [vault.snapshot.collections[0].id])
        shared.name = "Shared from iOS"
        let sharedID = try await vault.save(shared, call)
        try await vault.trash(sharedID, call)
        #expect(try await now().snapshot.items.first { $0.id == sharedID }?.isTrashed == true)
        try await vault.restore(sharedID, call)
        #expect(try await now().snapshot.items.first { $0.id == sharedID }?.isTrashed == false)
        try await vault.trash(sharedID, call)
        try await vault.deleteForever(sharedID, call)
        #expect(try await now().snapshot.items.contains { $0.id == sharedID } == false)
    }
}
