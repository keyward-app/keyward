import Foundation
import Testing
@testable import KeywardKit

/// The part of a Vaultwarden that keeps an account: `post_email_token`, `post_email` and `purge` of its sources.
private actor AccountServer {
    private(set) var email: String, hash: String, key: String
    private(set) var ciphers: [JSON]
    private(set) var calls: [[String]] = []
    private var asked: String?
    var silent = false

    init(email: String, hash: String, key: String, ciphers: [JSON]) { (self.email, self.hash, self.key, self.ciphers) = (email, hash, key, ciphers) }

    func fallSilent() { silent = true }

    func call(_ path: [String], _ body: JSON) throws -> JSON {
        calls.append(path)
        guard body["masterPasswordHash"].text == hash else { throw APIError.refused("Invalid password") }
        switch path {
        case ["accounts", "email-token"]: asked = body["newEmail"].text
        case ["accounts", "email"]:
            guard let new = body["newEmail"].text, new == asked, body["token"].text == "123456" else { throw APIError.refused("Token mismatch") }
            (email, hash, key, asked) = (new, body["newMasterPasswordHash"].text!, body["key"].text!, nil)
            if silent { throw APIError.unreachable("cut") }
        case ["ciphers", "purge"]: ciphers.removeAll { $0["organizationId"].isNull }
        default: throw APIError.status(404)
        }
        return .null
    }
}

/// Bitwarden's own keys and contents over the server above.
private struct AccountBackend: Backend {
    let server: AccountServer
    let real = BitwardenBackend(server: .us, deviceID: "d")

    func signIn(email: String, password: String, second: SecondFactor?, newDeviceCode: String?, known: Account?) async throws -> SignInStep { .newDevice }
    func sendTwoFactorEmail(email: String, password: String) async throws {}
    func refresh(_ tokens: Tokens) async throws -> Tokens { tokens }
    func sync(token: String) async throws -> JSON { ["ciphers": .array(await server.ciphers)] }
    func call(_ method: String, _ path: [String], _ body: JSON?, token: String) async throws -> JSON { try await server.call(path, body ?? .null) }
    func revision(token: String) async throws -> JSON { .null }
    func icon(domain: String, token: String) async throws -> Data? { nil }
    func banks(prefix: String, token: String) async throws -> JSON { .null }
    func bankIcon(_ id: String, token: String) async throws -> Data? { nil }
    func key(password: String, account: Account) throws -> SymmetricKeyPair { try real.key(password: password, account: account) }
    func cacheKey(_ key: SymmetricKeyPair) -> SymmetricKeyPair { real.cacheKey(key) }
    func open(_ sync: JSON, key: SymmetricKeyPair, account: Account) throws -> any VaultContents { try real.open(sync, key: key, account: account) }
}

@Suite struct EmailChangeTests {
    private static let password = "correct horse battery"

    private func open(_ kdf: Kdf = .pbkdf2(iterations: 100_000), in directory: URL = .temporaryDirectory.appending(path: UUID().uuidString), _ work: (Vault, AccountServer, SymmetricKeyPair) async throws -> Void) async throws {
        let key = try SymmetricKeyPair.generate(), master = try MasterKey.derive(password: Self.password, email: "Old@x.y", kdf: kdf)
        let wrapped = try EncString.encrypt(key.rawData(), with: master.stretch()).description
        func cipher(_ id: String, _ organization: JSON) throws -> JSON {
            ["id": .string(id), "type": 1, "organizationId": organization, "name": .string(try key.seal(id)), "login": ["password": .string(try key.seal("secret"))]]
        }
        let server = AccountServer(email: "Old@x.y", hash: try master.passwordHash(Self.password), key: wrapped, ciphers: [try cipher("mine", nil), try cipher("theirs", "o")])
        let storage = VaultStorage(directory: directory, keychain: .inMemory())
        defer { try? storage.forget() }
        let expiry = Data(#"{"exp":4102444800}"#.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
        try storage.keychain.set(JSONEncoder().encode(Tokens(access: "a.\(expiry).c", refresh: "r")), for: "tokens")
        let account = Account(id: "u", email: "Old@x.y", server: .us, kdf: kdf, protectedKey: wrapped, privateKey: nil)
        let vault = Vault(storage: storage, account: account, backend: AccountBackend(server: server))
        try await vault.adopt(["ciphers": .array(server.ciphers)], key: key)
        try await work(vault, server, key)
    }

    /// What a fresh device does with what the server now holds.
    private func opened(_ server: AccountServer, as email: String, _ kdf: Kdf) async throws -> SymmetricKeyPair {
        try BitwardenBackend(server: .us, deviceID: "new").key(password: Self.password, account: Account(id: "u", email: email, server: .us, kdf: kdf, protectedKey: await server.key, privateKey: nil))
    }

    @Test(arguments: [Kdf.pbkdf2(iterations: 100_000), .argon2id(iterations: 2, memoryMiB: 16, parallelism: 1)])
    func theVaultOpensUnderTheNewAddressOnly(_ kdf: Kdf) async throws {
        try await open(kdf) { vault, server, key in
            try await vault.requestEmailChange(to: " New@X.y ", password: Self.password)
            #expect(await server.email == "Old@x.y", "a code changes nothing yet")
            try await vault.changeEmail(to: " New@X.y ", code: " 123456\n", password: Self.password)
            #expect(await server.email == "new@x.y")
            let after = try await opened(server, as: "New@x.y", kdf)
            #expect(after.rawData() == key.rawData())
            #expect(try await after.open(#require(server.ciphers[0]["login"]["password"].text)) == "secret")
            await #expect(throws: APIError.badPassword) { try await opened(server, as: "old@x.y", kdf) }
            let hash = try MasterKey.derive(password: Self.password, email: "new@x.y", kdf: kdf).passwordHash(Self.password)
            #expect(await server.hash == hash)
            #expect(await !vault.isUnlocked)
        }
    }

    @Test func aWrongPasswordOrCodeChangesNothing() async throws {
        try await open { vault, server, key in
            let before = await server.key
            await #expect(throws: APIError.badPassword) { try await vault.requestEmailChange(to: "new@x.y", password: "wrong") }
            await #expect(throws: APIError.badPassword) { try await vault.changeEmail(to: "new@x.y", code: "123456", password: "wrong") }
            await #expect(throws: APIError.badPassword) { try await vault.purge(password: "wrong") }
            #expect(await server.calls.isEmpty, "a wrong password is found here")
            try await vault.requestEmailChange(to: "new@x.y", password: Self.password)
            await #expect(throws: APIError.refused("Token mismatch")) { try await vault.changeEmail(to: "new@x.y", code: "000000", password: Self.password) }
            await #expect(throws: APIError.refused("Token mismatch")) { try await vault.changeEmail(to: "other@x.y", code: "123456", password: Self.password) }
            #expect(await server.key == before)
            #expect(await vault.isUnlocked)
        }
    }

    @Test func anAnswerLostOnTheWayLosesNoVault() async throws {
        try await open { vault, server, key in
            try await vault.requestEmailChange(to: "new@x.y", password: Self.password)
            await server.fallSilent()
            await #expect(throws: APIError.unreachable("cut")) { try await vault.changeEmail(to: "new@x.y", code: "123456", password: Self.password) }
            #expect(try await opened(server, as: "new@x.y", .pbkdf2(iterations: 100_000)).rawData() == key.rawData())
        }
    }

    /// The server has accepted: that the copy here does not go away is not a refusal.
    @Test func aCopyThatStaysDoesNotUndoTheChange() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try await open(in: directory) { vault, server, _ in
            try await vault.requestEmailChange(to: "new@x.y", password: Self.password)
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }
            try await vault.changeEmail(to: "new@x.y", code: "123456", password: Self.password)
            #expect(await server.email == "new@x.y")
            #expect(await !vault.isUnlocked)
            #expect(FileManager.default.fileExists(atPath: directory.path), "it did stay")
        }
    }

    @Test func aPurgeTakesThePersonalItemsOnly() async throws {
        try await open { vault, server, _ in
            try await vault.purge(password: Self.password)
            #expect(await server.ciphers.map { $0["id"] } == ["theirs"])
            #expect(try await !vault.snapshot().items.contains { $0.id == "mine" })
            #expect(await !vault.isBehind)
        }
    }
}
