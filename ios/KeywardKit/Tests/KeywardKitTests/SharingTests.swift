import CryptoKit
import Foundation
import Testing
@testable import KeywardKit

/// `keyward-invitation.json` was made by the web client's crypto package.
@Suite struct SharingTests {
    private let account: Account
    private let backend: KeywardBackend
    private let key: SymmetricKeyPair
    private let sync: JSON
    private let invitation: JSON

    init() throws {
        func fixture(_ name: String) throws -> JSON {
            try JSON.exact(Data(contentsOf: #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))))
        }
        let stored = try fixture("keyward-account")
        invitation = try fixture("keyward-invitation")
        sync = stored["sync"]
        let server = Server(base: URL(string: "https://vault.example.com")!, kind: .keyward)
        account = Account(id: sync["profile"]["user_id"].text!, email: stored["email"].text!, server: server,
                          kdf: .salted(iterations: 3, memoryKiB: 65_536, parallelism: 4, salt: try #require(stored["kdf_salt"].text.flatMap { Data(base64Encoded: $0) })),
                          protectedKey: stored["protected_private_key"].text!, privateKey: nil)
        backend = KeywardBackend(server: server, deviceID: "d")
        key = try backend.key(password: stored["password"].text!, account: account)
    }

    private func contents(_ sync: JSON? = nil) throws -> KeywardContents { try #require(try backend.open(sync ?? self.sync, key: key, account: account) as? KeywardContents) }

    private actor Sent {
        var calls: [(path: [String], body: JSON)] = []
        func add(_ path: [String], _ body: JSON?) -> JSON { calls.append((path, body ?? .null)); return .null }
    }

    @Test func theWebClientsInvitationOpensAndAnyChangeIsForgery() async throws {
        let contents = try contents(), answer = invitation["answer"], token = invitation["token"].text!, hash = invitation["token_hash"].text!
        let invited = try await contents.open(invitation: token) { _, path, _ in #expect(path == ["invites", "by-token", hash]); return answer }
        #expect(invited.organization == "Семья" && invited.role == .member && invited.access == ["aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee": .read])
        #expect(invited.organizationCode == invitation["org_code"].text && invited.inviterCode == invitation["inviter_code"].text)

        var owner = answer
        let payload = String(decoding: Data(base64Encoded: answer["signed_payload"].text!)!, as: UTF8.self)
        owner["signed_payload"] = .string(Data(payload.replacingOccurrences(of: #""member""#, with: #""admin""#).utf8).base64EncodedString())
        var stranger = answer
        stranger["inviter_identity_public_key"] = .string(Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString())
        var otherKey = answer
        otherKey["wrapped_org_key"] = .string(try KeywardCrypto.seal(Data(repeating: 9, count: 32), key: KeywardCrypto.invitationKey(token), aad: Data(hash.utf8)))
        for bad in [owner, stranger, otherKey] { await #expect(throws: SharingError.forged) { try await contents.open(invitation: token) { _, _, _ in bad } } }
        await #expect(throws: SharingError.spent) { try await contents.open(invitation: token) { _, _, _ in throw APIError.refused("not found") } }
    }

    @Test func anInvitationMadeHereOpens() async throws {
        let contents = try contents(), organization = try #require(contents.snapshot.organizations.first), place = try #require(contents.snapshot.collections.first), sent = Sent()
        let made = try await contents.invite(to: organization.id, role: .admin, access: [place.id: .write], lifetime: 3600, server: account.server.base) { await sent.add($1, $2) }
        let body = try #require(await sent.calls.first).body, token = try InvitationLink.token(made.link.absoluteString, server: account.server.base)
        let bytes = try body.data()
        #expect(!String(decoding: bytes, as: UTF8.self).contains(token), "the server never sees it")
        let answer: JSON = ["signed_payload": body["signed_payload"], "payload_sig": body["payload_sig"], "wrapped_org_key": body["wrapped_org_key"],
                            "org_name_enc": try #require(sync["orgs"].array.first { $0["id"].text == organization.id })["name_enc"],
                            "inviter_identity_public_key": .string(contents.keys.signing.publicKey.rawRepresentation.base64EncodedString())]
        let invited = try await contents.open(invitation: token) { _, _, _ in answer }
        #expect(invited.organization == organization.name && invited.role == .admin && invited.access == [place.id: .write])
        #expect(invited.organizationCode == made.organizationCode && invited.inviterCode == made.inviterCode)
    }

    @Test func aNewCollectionOpensForTheOneWhoMadeIt() async throws {
        let contents = try contents(), organization = try #require(contents.snapshot.organizations.first), sent = Sent()
        #expect(organization.makesCollections && contents.snapshot.collections.allSatisfy { $0.isDeletable && !$0.isRenamable })
        try await contents.createCollection("Деньги", in: organization.id) { await sent.add($1, $2) }
        let made = try #require(await sent.calls.first)
        #expect(made.path == ["orgs", organization.id, "vaults"])
        #expect(!String(decoding: try made.body.data(), as: UTF8.self).contains("Деньги"))
        // The server gives it back in the form of the vaults that are there.
        var now = sync, vault = try #require(sync["vaults"].array.first { $0["org_id"].text == organization.id })
        for (name, value) in ["id": made.body["vault_id"], "name_enc": made.body["name_enc"], "wrapped_vault_key": made.body["wrapped_vault_key"], "key_version": 1] as [String: JSON] { vault[name] = value }
        now["vaults"] = .array(now["vaults"].array + [vault])
        #expect(try self.contents(now).snapshot.collections.contains { $0.name == "Деньги" && $0.organizationID == organization.id })
        try await contents.deleteCollection("v", in: organization.id) { method, path, _ in #expect(method == "DELETE" && path == ["vaults", "v"]); return .null }
    }

    @Test func aMembersKeyIsTakenOnlyFromItsIdentity() throws {
        let envelope = invitation["public_key"].text!, id = invitation["user_id"].text!
        let identity = try #require(Data(base64Encoded: invitation["answer"]["inviter_identity_public_key"].text!))
        #expect(KeywardCrypto.publicKey(envelope, identity: identity, userID: id) != nil)
        #expect(KeywardCrypto.publicKey(envelope, identity: identity, userID: account.id) == nil)
        #expect(KeywardCrypto.publicKey(envelope, identity: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation, userID: id) == nil)
    }

    @Test func linksOfOtherServersAreRefused() throws {
        let here = URL(string: "https://vault.example.com")!, token = String(repeating: "a", count: 43)
        #expect(try InvitationLink.token(" https://vault.example.com/#invite=\(token)\n", server: here) == token)
        #expect(throws: SharingError.otherServer("evil.example")) { try InvitationLink.token("https://evil.example/#invite=\(token)", server: here) }
        for text in ["", "hello", "https://vault.example.com/", "https://vault.example.com/#invite=short"] {
            #expect(throws: SharingError.notAnInvitation) { try InvitationLink.token(text, server: here) }
        }
    }

    /// The server's part is played here: after every request the vault must open whole.
    @Test func everythingOpensAtEveryStepOfANewKey() async throws {
        var now = sync
        let place = try #require(try contents().snapshot.collections.first)
        func change(_ list: String, _ id: String, _ body: (inout JSON) -> Void) {
            now[list] = .array(now[list].array.map { var v = $0; if v["id"].text == id { body(&v) }; return v })
        }
        let old = try #require(try contents().vaults[place.id])
        change("vaults", place.id) { $0["needs_rotation"] = true }
        now["folders"] = .array(now["folders"].array + [["id": "f-shared", "vault_id": .string(place.id), "name_enc": .string(try KeywardCrypto.seal(Data("Inside".utf8), key: old.key)), "revision_date": "r1"]])
        let before = try contents(now)
        #expect(before.staleCollection(in: place.organizationID!) == place.id)

        let keys = before.keys, envelope = Data(("keyward:pubkey:v1" + account.id).utf8) + keys.agreement.publicKey.rawRepresentation
        let me = Member(id: account.id, email: "", role: .owner, isMe: true, code: "", access: [place.id: .write], identity: keys.signing.publicKey.rawRepresentation.base64EncodedString(),
                        publicKey: (Data([1]) + keys.agreement.publicKey.rawRepresentation + (try keys.signing.signature(for: envelope))).base64EncodedString())
        let sent = Sent()
        try await before.renewKey(of: place.id, for: [me]) { await sent.add($1, $2) }
        let start = try #require(await sent.calls.last)
        #expect(start.path == ["vaults", place.id, "rotate"] && start.body["from_key_version"] == 1)
        change("vaults", place.id) {
            $0["key_version"] = 2; $0["name_enc"] = start.body["name_enc"]; $0["previous_key_enc"] = start.body["previous_key_enc"]
            $0["wrapped_vault_key"] = start.body["members"].array[0]["wrapped_vault_key"]
        }
        let middle = try contents(now)
        #expect(middle.snapshot.items.map(\.name) == before.snapshot.items.map(\.name) && middle.snapshot.folders.contains { $0.name == "Inside" } && middle.snapshot.collections == before.snapshot.collections)

        try await middle.renewKey(of: place.id, for: [me]) { await sent.add($1, $2) }
        let page = try #require(await sent.calls.last)
        #expect(page.path == ["vaults", place.id, "rotate", "items"] && page.body["key_version"] == 2 && page.body["items"].array.count == 1 && page.body["folders"].array.count == 1)
        for item in page.body["items"].array { change("items", item["item_id"].text!) { $0["data_enc"] = item["data_enc"]; $0["key_version"] = 2 } }
        for folder in page.body["folders"].array { change("folders", folder["folder_id"].text!) { $0["name_enc"] = folder["name_enc"] } }
        change("vaults", place.id) { $0["previous_key_enc"] = .null; $0["needs_rotation"] = false }
        let after = try contents(now)
        #expect(after.snapshot.items.map(\.name) == before.snapshot.items.map(\.name) && after.snapshot.folders.contains { $0.name == "Inside" } && after.staleCollection(in: place.organizationID!) == nil)
        let item = try #require(now["items"].array.first { $0["vault_id"].text == place.id })
        #expect(throws: CryptoError.macMismatch) {
            try KeywardCrypto.open(item["data_enc"].text!, key: old.key, aad: KeywardCrypto.itemContext(vault: place.id, item: item["id"].text!, type: item["item_type"].text!))
        }
    }
}

@Suite struct BitwardenSharingTests {
    private actor Server {
        var calls: [(method: String, path: [String], body: JSON)] = []
        let answers: [String: JSON]
        init(_ answers: [String: JSON]) { self.answers = answers }
        func answer(_ method: String, _ path: [String], _ body: JSON?) -> JSON { calls.append((method, path, body ?? .null)); return answers[path.last!] ?? .null }
    }

    /// The same vector as in `crates/vault/src/fingerprint.rs`, computed there by an independent program.
    @Test func theWordsAreBitwardens() throws {
        #expect(try Fingerprint.phrase(userID: "11111111-2222-3333-4444-555555555555", publicKey: Data(0...255) + Data(0...255)) == "preamble-dispersed-spree-doorknob-stable")
    }

    @Test(arguments: [(0, true, true, true), (1, true, true, true), (2, false, false, false), (3, false, false, false), (4, false, true, false)] as [(Int64, Bool, Bool, Bool)])
    func collectionsAreForThoseWhoRunThem(type: Int64, makes: Bool, renames: Bool, deletes: Bool) throws {
        let user = try SymmetricKeyPair.generate(), mine = try RSAPrivateKey.generate(), key = try SymmetricKeyPair.generate()
        let raw: JSON = ["profile": ["privateKey": .string(try EncString.encrypt(mine.pkcs8(), with: user).description), "organizations": [
            ["id": "o", "name": "Band", "type": .int(type), "permissions": ["editAnyCollection": true], "key": .string(try EncString.encrypt(key.rawData(), to: mine).description)]]],
            "collections": [["id": "c", "organizationId": "o", "name": .string(try key.seal("A"))], ["id": "d", "organizationId": "o", "name": .string(try key.seal("B")), "type": 1]]]
        let snapshot = BitwardenContents(raw: raw, ring: KeyRing(user: user, profile: raw["profile"])).snapshot
        #expect(snapshot.organizations.map(\.makesCollections) == [makes])
        #expect(snapshot.collections.map(\.isRenamable) == [renames, false] && snapshot.collections.map(\.isDeletable) == [deletes, false], "a member's own corner is nobody else's")
    }

    private func member(_ id: String, status: JSON, type: JSON = 2) -> JSON {
        ["id": .string(id), "userId": .string("u-" + id), "email": .string(id + "@x.y"), "status": status, "type": type, "groups": ["g"], "permissions": .null,
         "collections": [["id": "c1", "readOnly": false, "hidePasswords": true, "manage": true]]]
    }

    @Test func theKeyGoesToThePersonWhoseWordsWereShown() async throws {
        let user = try SymmetricKeyPair.generate(), mine = try RSAPrivateKey.generate(), hers = try RSAPrivateKey.generate(), organization = try SymmetricKeyPair.generate()
        let raw: JSON = ["profile": ["id": "me", "email": "me@x.y", "privateKey": .string(try EncString.encrypt(mine.pkcs8(), with: user).description), "organizations": [
            ["id": "o", "name": "Band", "type": 0, "organizationUserId": "m0", "key": .string(try EncString.encrypt(organization.rawData(), to: mine).description)]]],
            "collections": [["id": "c1", "organizationId": "o", "name": .string(try organization.seal("General"))]]]
        let contents = BitwardenContents(raw: raw, ring: KeyRing(user: user, profile: raw["profile"]))
        let publicKey = try hers.publicKey()
        let server = Server(["users": ["data": [member("anna", status: 1), member("new", status: 0), member("old", status: 2)]], "public-key": ["publicKey": .string(publicKey.base64EncodedString())]])
        let call: Call = { await server.answer($0, $1, $2) }

        let sharing = try await contents.sharing(of: "o", call)
        #expect(sharing.invitations.map(\.email) == ["new@x.y"] && sharing.members.map(\.isWaiting) == [true, false])
        let anna = try #require(sharing.members.first)
        #expect(anna.code == (try Fingerprint.phrase(userID: "u-anna", publicKey: publicKey)) && anna.waiting == ["c1": .write])
        try await contents.admit(anna, in: "o", call)
        let confirmed = try #require(await server.calls.last)
        #expect(confirmed.path == ["organizations", "o", "users", "anna", "confirm"])
        #expect(try EncString(#require(confirmed.body["key"].text)).decrypt(with: hers) == organization.rawData())

        try await contents.give(.read, in: "c1", to: sharing.members[1], call)
        let edited = try #require(await server.calls.last)
        #expect(edited.method == "PUT" && edited.path.last == "old" && edited.body["type"] == 2 && edited.body["groups"] == ["g"])
        #expect(edited.body["collections"] == [["id": "c1", "readOnly": true, "hidePasswords": true, "manage": false]], "the rest stays")
        try await contents.takeAccess(in: "c1", from: "old", call)
        #expect(await server.calls.last?.body["collections"] == [])
        try await contents.createCollection("Money", in: "o", call)
        let new = try #require(await server.calls.last)
        #expect(new.method == "POST" && new.path == ["organizations", "o", "collections"] && organization.open(new.body["name"].text!) == "Money")
        #expect(new.body["users"].array.map { $0["id"] } == ["m0"] && new.body["users"].array.first?["manage"] == true)
        await #expect(throws: APIError.unreadable, "without the list everyone would lose access") { try await contents.renameCollection("c1", to: "Work", in: "o", call) }
        #expect(await server.calls.last?.method == "GET")
        let access: JSON = [["id": "anna", "readOnly": true, "hidePasswords": true, "manage": false]]
        let kept = Server(["details": ["users": access, "groups": [["id": "g"]], "externalId": "x"]])
        try await contents.renameCollection("c1", to: "Work", in: "o") { await kept.answer($0, $1, $2) }
        let renamed = try #require(await kept.calls.last)
        #expect(renamed.method == "PUT" && renamed.path == ["organizations", "o", "collections", "c1"] && organization.open(renamed.body["name"].text!) == "Work")
        #expect(renamed.body["users"] == access && renamed.body["groups"] == [["id": "g"]] && renamed.body["externalId"] == "x")
        try await contents.deleteCollection("c1", in: "o", call)
        #expect(await server.calls.last?.method == "DELETE")
        try await contents.remove(member: "m0", from: "o", call)
        #expect(await server.calls.last?.path == ["organizations", "o", "leave"])
    }
}

private func enter(_ email: String, _ server: Server) async throws -> Vault {
    let id = UUID().uuidString
    let storage = VaultStorage(directory: FileManager.default.temporaryDirectory.appending(path: id), keychain: .inMemory())
    guard case .done(let vault) = try await Vault.signIn(storage: storage, server: server, email: email, password: ProcessInfo.processInfo.environment["KW_SHARE_PASSWORD"]!, second: nil) else { throw VaultError.damaged }
    return vault
}

/// Two throwaway accounts with the same password: `KW_SHARE_SERVER=… KW_SHARE_OWNER=… KW_SHARE_GUEST=… KW_SHARE_PASSWORD=… swift test --filter SharingLive`
@Suite(.enabled(if: ProcessInfo.processInfo.environment["KW_SHARE_SERVER"] != nil)) struct SharingLiveTests {
    @Test func aGuestIsLetInAndOut() async throws {
        let env = ProcessInfo.processInfo.environment, server = try await Server(selfHosted: env["KW_SHARE_SERVER"]!).identified()
        let owner = try await enter(env["KW_SHARE_OWNER"]!, server), guest = try await enter(env["KW_SHARE_GUEST"]!, server)
        let id = try await owner.createOrganization("Band", collection: "General")
        let place = try #require(try await owner.snapshot().collections.first { $0.organizationID == id })
        for n in 1...3 {
            var draft = ItemDraft(new: .login, organizationID: id, collectionIDs: [place.id])
            draft.name = "Song \(n)"; draft.values = ["password": "p\(n)"]
            // Together more than one page of a key change.
            draft.notes = String(repeating: "la ", count: 150_000)
            try await owner.save(draft)
        }
        func member() async throws -> Member? { try await owner.sharing(of: id).members.first { !$0.isMe } }
        func songs(_ vault: Vault) async throws -> [String?] { try await vault.sync(); return try await vault.snapshot().items.filter { $0.organizationID == id }.map { $0.value("password") } }

        let cancelled = try await owner.invite(to: id, role: .member, access: [:], lifetime: 3600)
        try await owner.cancel(invitation: #require(try await owner.sharing(of: id).invitations.first).id, in: id)
        await #expect(throws: SharingError.spent) { try await guest.open(invitation: cancelled.link.absoluteString) }

        let made = try await owner.invite(to: id, role: .member, access: [place.id: .read], lifetime: 3600)
        #expect(try await owner.sharing(of: id).invitations.map(\.access) == [[place.id: .read]])
        await #expect(throws: SharingError.alreadyIn) { try await owner.open(invitation: made.link.absoluteString) }
        let invited = try await guest.open(invitation: made.link.absoluteString)
        #expect(invited.organization == "Band" && invited.organizationCode == made.organizationCode && invited.inviterCode == made.inviterCode)
        try await guest.accept(invited)
        #expect(try await guest.snapshot().organizations.contains { $0.id == id && !$0.isManaged }, "in")
        #expect(try await songs(guest).isEmpty, "without a key yet")
        await #expect(throws: SharingError.spent) { try await guest.open(invitation: made.link.absoluteString) }

        var other = try #require(try await member())
        #expect(other.waiting == [place.id: .read] && other.access.isEmpty && !other.isChanged)
        #expect(try await guest.sharing(of: id).me?.code == other.code, "the same code on both sides")
        try await owner.admit(other, in: id)
        #expect(try await songs(guest) == ["p1", "p2", "p3"])
        #expect(try await guest.snapshot().collections.first { $0.id == place.id }?.readOnly == true)
        other = try #require(try await member())
        #expect(other.waiting.isEmpty && other.access == [place.id: .read])
        try await owner.setAccess(.write, in: place.id, of: other, organizationID: id)
        #expect(try await songs(guest).count == 3)
        #expect(try await guest.snapshot().collections.first { $0.id == place.id }?.readOnly == false)

        try await owner.setAccess(nil, in: place.id, of: other, organizationID: id)
        #expect(try await !owner.needsNewKeys(in: id), "a new key")
        #expect(try await songs(owner) == ["p1", "p2", "p3"], "everything opens")
        #expect(try await songs(guest).isEmpty)
        other = try #require(try await member())
        #expect(other.waiting.isEmpty && other.access.isEmpty, "what was taken away is not offered again")

        try await owner.setAccess(.read, in: place.id, of: other, organizationID: id)
        #expect(try await songs(guest) == ["p1", "p2", "p3"], "with the new key")
        try await owner.setRole(.admin, of: other, in: id)
        try await guest.sync()
        #expect(try await guest.snapshot().organizations.contains { $0.id == id && $0.isManaged })
        try await owner.setRole(.member, of: other, in: id)

        try await owner.remove(other, from: id)
        #expect(try await !owner.needsNewKeys(in: id))
        #expect(try await songs(owner) == ["p1", "p2", "p3"])
        try await guest.sync()
        #expect(try await !guest.snapshot().organizations.contains { $0.id == id })
        #expect(try await member() == nil)

        try await guest.accept(guest.open(invitation: owner.invite(to: id, role: .admin, access: [place.id: .write], lifetime: 3600).link.absoluteString))
        other = try #require(try await member())
        try await owner.admit(other, in: id)
        try await owner.handOver(id, to: other)
        #expect(try await !owner.snapshot().organizations.contains { $0.id == id && $0.isOwned })
        try await owner.remove(#require(owner.sharing(of: id).me), from: id)
        #expect(try await !owner.snapshot().organizations.contains { $0.id == id })
        try await guest.sync()
        #expect(try await guest.needsNewKeys(in: id))
        try await guest.renewKeys(in: id)
        #expect(try await !guest.needsNewKeys(in: id))
        #expect(try await songs(guest) == ["p1", "p2", "p3"])
        try await guest.deleteOrganization(id, password: env["KW_SHARE_PASSWORD"]!)
    }

    /// Before an organization is deleted what is dear is taken out of it, files and the trash included.
    @Test func itemsMoveOutBeforeTheOrganizationIsDeleted() async throws {
        let env = ProcessInfo.processInfo.environment, server = try await Server(selfHosted: env["KW_SHARE_SERVER"]!).identified()
        let owner = try await enter(env["KW_SHARE_OWNER"]!, server)
        let id = try await owner.createOrganization("Old band", collection: "General")
        let place = try #require(try await owner.snapshot().collections.first { $0.organizationID == id })
        func save(_ name: String) async throws -> String {
            var draft = ItemDraft(new: .login, organizationID: id, collectionIDs: [place.id])
            draft.name = name; draft.values = ["password": name, "username": "me"]; draft.favorite = true
            return try await owner.save(draft)
        }
        let song = try await save("Song"), thrown = try await save("Thrown"), left = try await save("Left")
        try await owner.uploadAttachment(to: owner.item(song), name: "notes.txt", plainData: Data("la la".utf8))
        try await owner.trash(thrown)

        #expect(owner.movesBetweenVaults)
        try await owner.move([song, thrown], toCollection: nil)
        let moved = try await owner.item(song)
        #expect(moved.organizationID == nil && moved.collectionIDs.isEmpty && moved.isFavorite && moved.value("password") == "Song")
        #expect(try await owner.downloadAttachment(#require(moved.attachments.first), cipherID: song) == Data("la la".utf8))
        #expect(try await owner.snapshot().items.first { $0.id == thrown }.map { $0.isTrashed && $0.organizationID == nil } == true)

        try await owner.move([song], toCollection: place.id)
        #expect(try await owner.item(song).collectionIDs == [place.id])
        await #expect(throws: VaultError.notFound) { try await owner.move([song, "gone"], toCollection: nil) }
        #expect(try await owner.item(song).organizationID == nil, "what had moved is shown where it is now")

        try await owner.deleteOrganization(id, password: env["KW_SHARE_PASSWORD"]!)
        #expect(try await owner.item(song).value("password") == "Song")
        #expect(try await owner.downloadAttachment(#require(owner.item(song).attachments.first), cipherID: song) == Data("la la".utf8))
        #expect(try await !owner.snapshot().items.contains { $0.id == left })
    }
}

/// The same against a Vaultwarden without mail, which accepts for people who have an account: `KW_SHARE_VAULTWARDEN=…` with the names above.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["KW_SHARE_VAULTWARDEN"] != nil)) struct BitwardenSharingLiveTests {
    @Test func aGuestIsLetInAndOut() async throws {
        let env = ProcessInfo.processInfo.environment, server = try await Server(selfHosted: env["KW_SHARE_VAULTWARDEN"]!).identified()
        let owner = try await enter(env["KW_SHARE_OWNER"]!, server), guest = try await enter(env["KW_SHARE_GUEST"]!, server)
        let id = try await owner.createOrganization("Band", collection: "General")
        let place = try #require(try await owner.snapshot().collections.first { $0.organizationID == id })
        var draft = ItemDraft(new: .login, organizationID: id, collectionIDs: [place.id])
        draft.name = "Song"; draft.values = ["password": "p1"]
        try await owner.save(draft)
        func member() async throws -> Member? { try await owner.sharing(of: id).members.first { !$0.isMe } }
        func songs() async throws -> [String?] { try await guest.sync(); return try await guest.snapshot().items.filter { $0.organizationID == id }.map { $0.value("password") } }

        try await owner.invite(email: "nobody-\(UUID().uuidString)@keyward.test", to: id, role: .member, access: [:])
        let open = try #require(try await owner.sharing(of: id).invitations.first)
        #expect(open.email?.hasPrefix("nobody-") == true)
        try await owner.cancel(invitation: open.id, in: id)
        #expect(try await owner.sharing(of: id).invitations.isEmpty)

        try await owner.invite(email: env["KW_SHARE_GUEST"]!, to: id, role: .member, access: [place.id: .read])
        var other = try #require(try await member())
        let hers = try await guest.ownCode()
        #expect(other.isWaiting && other.waiting == [place.id: .read] && other.code == hers)
        #expect(try await songs().isEmpty)
        try await owner.admit(other, in: id)
        #expect(try await songs() == ["p1"])
        #expect(try await guest.snapshot().organizations.contains { $0.id == id && !$0.isManaged })
        #expect(try await guest.snapshot().collections.first { $0.id == place.id }?.readOnly == true)
        #expect(try await guest.sharing(of: id).members.map(\.isMe) == [true])

        other = try #require(try await member())
        #expect(!other.isWaiting && other.access == [place.id: .read])
        try await owner.setAccess(.write, in: place.id, of: other, organizationID: id)
        try await guest.sync()
        #expect(try await guest.snapshot().collections.first { $0.id == place.id }?.readOnly == false)
        try await owner.setAccess(nil, in: place.id, of: other, organizationID: id)
        #expect(try await songs().isEmpty)
        try await owner.setRole(.admin, of: other, in: id)
        #expect(try await songs() == ["p1"])
        #expect(try await guest.sharing(of: id).members.count == 2)
        try await owner.remove(other, from: id)
        #expect(try await songs().isEmpty)
        #expect(try await !guest.snapshot().organizations.contains { $0.id == id })

        try await owner.invite(email: env["KW_SHARE_GUEST"]!, to: id, role: .member, access: [place.id: .read])
        try await owner.admit(#require(try await member()), in: id)
        try await guest.sync()
        try await guest.remove(#require(guest.sharing(of: id).me), from: id)
        #expect(try await !guest.snapshot().organizations.contains { $0.id == id })
        #expect(try await member() == nil)
        try await owner.deleteOrganization(id, password: env["KW_SHARE_PASSWORD"]!)
    }
}
