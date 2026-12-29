import Foundation
import Testing
@testable import KeywardKit

/// A Bitwarden server in memory: one item, a revision per write, and answers that can be held back.
private actor FakeServer {
    private(set) var cipher: JSON
    private var revision = 1
    private(set) var writes = 0
    private(set) var pulls = 0
    var failsPulls = false
    private var holdsNext = false
    private var held: CheckedContinuation<Void, Never>?

    init(cipher: JSON) { self.cipher = cipher }

    func failPulls() { failsPulls = true }
    func holdNextPull() { holdsNext = true }
    func waitForHeld() async { while held == nil { await Task.yield() } }
    func release() { held?.resume(); held = nil }

    var date: JSON { .int(Int64(revision)) }

    func putInOrganization() { cipher["organizationId"] = "o"; revision += 1 }

    func call(_ method: String, _ path: [String], _ body: JSON?) throws -> JSON {
        switch (method, path.count, path.last) {
        case ("GET", _, _): return cipher
        case ("PUT", 3, let step):
            revision += 1
            cipher["deletedDate"] = step == "delete" ? "2026-01-01T00:00:00Z" : nil
            cipher["revisionDate"] = .string("r\(revision)")
            return step == "delete" ? nil : cipher
        case ("DELETE", _, _): revision += 1; return nil
        case ("POST", 1, "folders"): revision += 1; return ["id": "f1", "name": body?["name"] ?? nil]
        default: return try put(body ?? nil)
        }
    }

    func pull() async throws -> JSON {
        pulls += 1
        if failsPulls { throw APIError.unreachable("test") }
        let answer: JSON = ["ciphers": .array([cipher])]
        await holdBack()
        return answer
    }

    func holdBack() async {
        guard holdsNext else { return }
        holdsNext = false
        await withCheckedContinuation { held = $0 }
    }

    func put(_ body: JSON) throws -> JSON {
        guard body["lastKnownRevisionDate"] == cipher["revisionDate"] else { throw APIError.conflict }
        revision += 1
        writes += 1
        cipher = body
        cipher["revisionDate"] = .string("r\(revision)")
        return cipher
    }
}

private struct FakeBackend: Backend {
    let server: FakeServer
    let userKey: SymmetricKeyPair

    func signIn(email: String, password: String, second: SecondFactor?, newDeviceCode: String?, known: Account?) async throws -> SignInStep { .newDevice }
    func sendTwoFactorEmail(email: String, password: String) async throws {}
    func refresh(_ tokens: Tokens) async throws -> Tokens { await server.holdBack(); return Tokens(access: "new", refresh: "new") }
    func sync(token: String) async throws -> JSON { try await server.pull() }
    func call(_ method: String, _ path: [String], _ body: JSON?, token: String) async throws -> JSON { try await server.call(method, path, body) }
    func revision(token: String) async throws -> JSON { await server.date }
    func icon(domain: String, token: String) async throws -> Data? { nil }
    func banks(prefix: String, token: String) async throws -> JSON { .null }
    func bankIcon(_ id: String, token: String) async throws -> Data? { nil }
    func key(password: String, account: Account) throws -> SymmetricKeyPair { userKey }
    func cacheKey(_ key: SymmetricKeyPair) -> SymmetricKeyPair { key }
    func open(_ sync: JSON, key: SymmetricKeyPair, account: Account) throws -> any VaultContents {
        BitwardenContents(raw: sync, ring: KeyRing(user: key, profile: [:]))
    }
}

@Suite struct VaultTests {
    private let key: SymmetricKeyPair
    private let server: FakeServer

    init() throws {
        key = try .generate()
        server = FakeServer(cipher: [
            "id": "a1", "type": 1, "name": .string(try key.seal("Mail")), "revisionDate": "r1",
            "login": ["username": .string(try key.seal("me")), "password": .string(try key.seal("old"))],
        ])
    }

    /// An open vault, as one device sees it.
    private func device(_ work: (Vault) async throws -> Void) async throws {
        let id = UUID().uuidString
        let storage = VaultStorage(directory: FileManager.default.temporaryDirectory.appending(path: id), keychain: .inMemory())
        let expiry = Data(#"{"exp":4102444800}"#.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
        try storage.keychain.set(JSONEncoder().encode(Tokens(access: "a.\(expiry).c", refresh: "r")), for: "tokens")
        let account = Account(id: "u", email: "e", server: .us, kdf: .pbkdf2(iterations: 600_000), protectedKey: "", privateKey: nil)
        let vault = Vault(storage: storage, account: account, backend: FakeBackend(server: server, userKey: key))
        try await vault.adopt(server.pull(), key: key)
        do { try await work(vault) } catch { try storage.forget(); throw error }
        try storage.forget()
    }

    private func edit(_ vault: Vault, _ id: String = "a1", _ change: (inout ItemDraft) -> Void) async throws -> ItemDraft {
        var draft = ItemDraft(editing: try await vault.item(id))
        change(&draft)
        return draft
    }

    @Test func aSavedEditIsShown() async throws {
        try await device { vault in
            try await vault.save(edit(vault) { $0.name = "Post" })
            #expect(try await vault.item("a1").name == "Post")
            #expect(await !vault.isBehind)
        }
    }

    @Test func aSlowPullDoesNotBringTheOldValueBack() async throws {
        try await device { vault in
            await server.holdNextPull()
            let slow = Task { try await vault.sync() }
            await server.waitForHeld()
            try await vault.save(edit(vault) { $0.name = "Post" })
            await server.release()
            try await slow.value
            #expect(try await vault.item("a1").name == "Post")
        }
    }

    @Test func aLateAnswerDoesNotBringASignedOutSessionBack() async throws {
        try await device { vault in
            let stored = try await vault.freshTokens(after: nil)
            await server.holdNextPull()
            let late = Task { try await vault.freshTokens(after: stored) }
            await server.waitForHeld()
            try await vault.signOut()
            await server.release()
            await #expect(throws: VaultError.locked) { try await late.value }
            await #expect(throws: APIError.sessionEnded) { try await vault.freshTokens(after: nil) }
        }
    }

    @Test func anEditOnAnOldCopyKeepsBothChanges() async throws {
        try await device { phone in
            try await device { desktop in
                try await desktop.save(edit(desktop) { $0.values["password"] = "new" })
                try await phone.save(edit(phone) { $0.name = "Post" })
                let item = try await phone.item("a1")
                #expect(item.name == "Post" && item.value("password") == "new")
            }
        }
    }

    @Test func theSameValueChangedTwiceIsAConflict() async throws {
        try await device { phone in
            try await device { desktop in
                try await desktop.save(edit(desktop) { $0.name = "Desktop" })
                let draft = try await edit(phone) { $0.name = "Phone" }
                await #expect(throws: APIError.conflict) { try await phone.save(draft) }
                #expect(try await phone.item("a1").name == "Desktop")
            }
        }
    }

    @Test func aWriteWithoutAnAnswerToThePullIsStillDone() async throws {
        try await device { vault in
            await server.failPulls()
            try await vault.deleteFolder("f1")
            #expect(await vault.isBehind)
        }
    }

    @Test func ownWritesDoNotPullTheWholeVault() async throws {
        try await device { vault in
            let before = await server.pulls
            try await vault.save(edit(vault) { $0.name = "Post" })
            try await vault.save(edit(vault) { $0.values["password"] = "new" })
            #expect(try await vault.item("a1").value("password") == "new")
            try await vault.trash("a1")
            #expect(try await vault.item("a1").isTrashed)
            try await vault.restore("a1")
            #expect(try await !vault.item("a1").isTrashed)
            try await vault.createFolder("Home")
            #expect(try await vault.snapshot().folders.map(\.name) == ["Home"])
            // What was shown is also what is kept for the next unlock.
            await vault.lock()
            try await vault.unlock(password: "")
            #expect(try await vault.item("a1").name == "Post")
            try await vault.deleteForever("a1")
            #expect(try await vault.snapshot().items.isEmpty)
            #expect(await server.pulls == before)
            #expect(await !vault.isBehind)
        }
    }

    @Test func anItemOfAnOrganizationPullsTheWholeVault() async throws {
        try await device { vault in
            await server.putInOrganization()
            try await vault.sync()
            let before = await server.pulls
            try await vault.trash("a1")
            #expect(await server.pulls == before + 1)
        }
    }

    @Test func anUnchangedVaultIsNotPulledAgain() async throws {
        try await device { phone in
            try await device { desktop in
                try await phone.sync()
                let before = await server.pulls
                try await phone.sync(ifChanged: true)
                #expect(await server.pulls == before)
                try await desktop.save(edit(desktop) { $0.name = "Desktop" })
                try await phone.sync(ifChanged: true)
                #expect(try await phone.item("a1").name == "Desktop")
                try await phone.sync()
                #expect(await server.pulls == before + 2)
            }
        }
    }

    // MARK: The false vault

    private func falseVault(_ work: (Vault, VaultStorage) async throws -> Void) async throws {
        let id = UUID().uuidString
        let storage = VaultStorage(directory: FileManager.default.temporaryDirectory.appending(path: id), keychain: .inMemory())
        let model = Account(id: "u", email: "e", server: .eu, kdf: .pbkdf2(iterations: 600_000), protectedKey: "", privateKey: nil)
        do { try await work(Vault.createLocal(storage: storage, like: model, email: "Me@x.org", password: "1470"), storage) } catch { try storage.forget(); throw error }
        try storage.forget()
    }

    private func reopened(_ storage: VaultStorage, _ password: String) async throws -> Vault {
        let vault = try Vault(storage: storage, account: #require(try storage.account()))
        try await vault.unlock(password: password)
        return vault
    }

    @Test func aFalseVaultAnswersAsIfTheServerWereAway() async throws {
        try await falseVault { vault, _ in
            let away = APIError.unreachable("")
            await #expect(throws: away) { try await vault.purge(password: "1470") }
            await #expect(throws: APIError.badPassword) { try await vault.purge(password: "0000") }
            await #expect(throws: away) { try await vault.requestEmailChange(to: "new@x.org", password: "1470") }
            await #expect(throws: away) { try await vault.changeEmail(to: "new@x.org", code: "1", password: "1470") }
            await #expect(throws: away) { try await vault.createOrganization("Band", collection: "General") }
            await #expect(throws: away) { try await vault.deleteCollection("c", in: "o") }
            #expect(await vault.isUnlocked)
        }
    }

    @Test func aFalseVaultKeepsItsWritesWithoutAServer() async throws {
        try await falseVault { vault, storage in
            var draft = ItemDraft(new: .login)
            draft.name = "Shop"
            draft.values["password"] = "one"
            let id = try await vault.save(draft)
            try await vault.save(edit(vault, id) { $0.values["password"] = "two" })
            try await vault.createFolder("Home")
            let again = try await reopened(storage, "1470")
            #expect(try await again.item(id).value("password") == "two")
            #expect(try await again.snapshot().folders.map(\.name) == ["Home"])
            let home = try await again.snapshot().folders[0].id
            try await again.move(id, to: home)
            #expect(try await again.item(id).folderID == home)
            try await again.move(id, to: nil)
            #expect(try await again.item(id).folderID == nil)
            #expect(try await again.item(id).value("password") == "two")
            try await again.trash(id)
            #expect(try await again.item(id).isTrashed)
            try await again.restore(id)
            #expect(try await !again.item(id).isTrashed)
            try await again.deleteForever(id)
            #expect(try await again.snapshot().items.isEmpty)
        }
    }

    @Test func nothingInTheClearSaysAVaultIsFalse() async throws {
        try await falseVault { vault, storage in
            let account = try #require(try storage.account())
            #expect(account.server == .eu && account.email == "me@x.org" && account.privateKey != nil)
            for name in try FileManager.default.contentsOfDirectory(atPath: storage.directory.path) {
                let text = String(decoding: try Data(contentsOf: storage.directory.appending(path: name)), as: UTF8.self)
                #expect(!text.contains("local") && !text.contains("decoy"))
            }
        }
    }

    @Test func copiesAreIndependent() async throws {
        try await falseVault { copy, storage in
            try await device { real in
                try await copy.copyIn(real.snapshot().items, folders: [])
                try await copy.copyIn(real.snapshot().items, folders: [])
                let mine = try await copy.snapshot().items
                #expect(mine.map(\.name) == ["Mail"] && mine[0].value("password") == "old" && mine[0].id != "a1")
                try await copy.save(edit(copy, mine[0].id) { $0.values["password"] = "fake" })
                #expect(try await real.item("a1").value("password") == "old")
                #expect(await server.writes == 0)
            }
        }
    }

    @Test func aNewCodeReplacesTheOldOne() async throws {
        try await falseVault { vault, storage in
            try await vault.changeLocal(password: "2581")
            _ = try await reopened(storage, "2581")
            await #expect(throws: APIError.badPassword) { try await reopened(storage, "1470") }
        }
    }

    #if DEBUG
    @Test func theDemoHasAllThatScreensShow() async throws {
        let id = UUID().uuidString
        let storage = VaultStorage(directory: FileManager.default.temporaryDirectory.appending(path: id), keychain: .inMemory())
        defer { try? storage.forget() }
        let file = """
        {"folders":[{"id":"f","name":"Home"}],"items":[
        {"type":1,"name":"Mail","folderId":"f","login":{"username":"a","password":"p"}},
        {"type":2,"name":"Old"},{"type":1,"name":"Shop","login":{"username":"team"}}]}
        """
        let vault = try await Vault.createDemo(storage: storage, email: "a@example.com", password: "demo", file: Data(file.utf8), files: ["Mail": [("scan.pdf", 1200)]],
                                               organization: "Studio", collection: "Common", shared: ["Shop"], trashed: ["Old"])
        await vault.lock()
        try await vault.unlock(password: "demo")
        let snapshot = try await vault.snapshot()
        func item(_ name: String) throws -> Item { try #require(snapshot.items.first { $0.name == name }) }
        #expect(snapshot.items.count == 3 && snapshot.folders.map(\.name) == ["Home"])
        #expect(try item("Mail").attachments.map(\.fileName) == ["scan.pdf"])
        #expect(try item("Mail").folderID == snapshot.folders[0].id)
        #expect(try item("Old").isTrashed)
        #expect(snapshot.organizations.map(\.name) == ["Studio"] && snapshot.collections.map(\.name) == ["Common"])
        #expect(try item("Shop").collectionIDs == [snapshot.collections[0].id] && item("Shop").organizationID == snapshot.organizations[0].id)
    }
    #endif

    /// Without a zone the screens could not read it, and the day of an item looked unlike that of a real vault.
    @Test func aLocalVaultWritesWholeDates() async throws {
        let storage = VaultStorage(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), keychain: .inMemory())
        defer { try? storage.forget() }
        let account = try Account(id: "", email: "a@example.com", server: Server(selfHosted: "https://vault.example.com"), kdf: .pbkdf2(iterations: 600_000), protectedKey: "", privateKey: nil)
        let vault = try await Vault.createLocal(storage: storage, like: account, email: "a@example.com", password: "1234")
        var draft = ItemDraft(new: .note)
        draft.name = "Note"
        try await vault.save(draft)
        let changed = try #require(try await vault.snapshot().items.first?.changed)
        let date = try Date(changed, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        #expect(abs(date.timeIntervalSinceNow) < 60)
    }

    @Test func aRealVaultTakesNoCopies() async throws {
        try await device { real in
            await #expect(throws: VaultError.damaged) { try await real.copyIn([], folders: []) }
            await #expect(throws: VaultError.damaged) { try await real.changeLocal(password: "1") }
        }
    }
}

@Test func aServerMayNotAskForLessWorkThanBefore() throws {
    let strong = Kdf.pbkdf2(iterations: 600_000), memory = Kdf.argon2id(iterations: 3, memoryMiB: 64, parallelism: 4)
    #expect(throws: CryptoError.self) { try Kdf.pbkdf2(iterations: 100_000).checked(against: strong) }
    #expect(throws: CryptoError.self) { try strong.checked(against: memory) }
    #expect(throws: CryptoError.self) { try Kdf.argon2id(iterations: 3, memoryMiB: 32, parallelism: 4).checked(against: memory) }
    #expect(try strong.checked(against: strong) == strong)
    #expect(try memory.checked(against: strong) == memory)
    #expect(try strong.checked(against: nil) == strong)
}
