import Foundation
import Synchronization
import Testing
@testable import KeywardKit

/// Both places of the book: anybody may change them, and either may fail.
private final class Book: Sendable {
    struct Failure: Error {}
    struct State { var list: Data?, witness: Data?, readFails = false, listFails = false, witnessFails = false }
    let state = Mutex(State())
    subscript<T: Sendable>(_ part: WritableKeyPath<State, T> & Sendable) -> T {
        get { state.withLock { $0[keyPath: part] } }
        set { state.withLock { $0[keyPath: part] = newValue } }
    }

    var book: RuleBook {
        RuleBook(list: .init { self[\.list] } set: { data in try self.state.withLock { if $0.listFails { throw Failure() }; $0.list = data } },
                 witness: .init { if self[\.readFails] { throw Failure() }; return self[\.witness] }
                 // As the keychain does: the old one is gone before the new one fails.
                 set: { data in try self.state.withLock { $0.witness = nil; if $0.witnessFails { throw Failure() }; $0.witness = data } })
    }
}

/// Where the rule of confirming every show and copy lies, and what is left of it when somebody without the key was at it.
@Suite struct SecretRuleTests {
    private let on = Data(#"{"isOn":true,"pause":0}"#.utf8), off = Data(#"{"isOn":false,"pause":300}"#.utf8), unknown = Data()

    private struct Place {
        let storage: VaultStorage, book: Book, account: Account, key: SymmetricKeyPair
        var copy: URL { storage.directory.appending(path: "vault.sealed") }

        func open() async throws -> Vault {
            let vault = try Vault(storage: storage, account: #require(try storage.account()))
            try await vault.unlock(password: "1470")
            return vault
        }
        func rule() async throws -> Data? { try await open().snapshot().secretRule }
        func set(_ rule: Data) async throws { try await open().setSecretRule(rule) }
        /// The server's answer to a new sign-in knows nothing of a rule.
        func signIn(key: SymmetricKeyPair? = nil, id: String? = nil) async throws -> Vault {
            try storage.saveAccount(account)
            let vault = try Vault(storage: storage, account: account)
            try await vault.adopt(LocalVault.empty(id: id ?? account.id, email: account.email), key: key ?? self.key, local: true)
            return vault
        }
        func edit(id: String, server: Server = .eu) throws {
            try storage.saveAccount(Account(id: id, email: account.email, server: server, kdf: account.kdf, protectedKey: account.protectedKey, privateKey: account.privateKey))
        }
    }

    private func place(_ work: (Place) async throws -> Void) async throws {
        let book = Book()
        let storage = VaultStorage(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), keychain: .inMemory(), rules: book.book)
        defer { try? storage.forget() }
        let model = Account(id: "u", email: "e", server: .eu, kdf: .pbkdf2(iterations: 600_000), protectedKey: "", privateKey: nil)
        let vault = try await Vault.createLocal(storage: storage, like: model, email: "me@x.org", password: "1470")
        try await work(Place(storage: storage, book: book, account: #require(try storage.account()), key: #require(await vault.key)))
    }

    private func write(in vault: Vault) async throws {
        var draft = ItemDraft(new: .note)
        draft.name = "Note"
        try await vault.save(draft)
    }

    @Test func neverSetIsNothingAndLeavesNothing() async throws {
        try await place { place in
            try await write(in: place.open())
            let found = try await place.rule()
            #expect(found == nil && place.book[\.list] == nil && place.book[\.witness] == nil)
        }
    }

    @Test func whatWasSetIsThereAfterALockAndAWrite() async throws {
        try await place { place in
            let vault = try await place.open()
            try await vault.setSecretRule(on)
            try await write(in: vault)
            #expect(try await vault.snapshot().secretRule == on)
            await vault.lock()
            #expect(await vault.secretRule == nil)
            #expect(try await place.rule() == on)
            #expect(try await place.open().snapshot().items.count == 1)
            try await place.set(off)
            #expect(try await place.rule() == off)
        }
    }

    @Test func oneErasedOrChangedPlaceAsksUntilItIsSetAnew() async throws {
        let harms: [@Sendable (Book) -> Void] = [{ $0[\.list] = nil }, { $0[\.list] = Data() }, { $0[\.list] = Data(#"{"rules":{},"isLost":false}"#.utf8) }, { $0[\.witness] = nil }, { $0[\.witness] = Data("x".utf8) }]
        for harm in harms {
            try await place { place in
                try await place.set(on)
                harm(place.book)
                let vault = try await place.open()
                try await write(in: vault)
                #expect(try await vault.snapshot().secretRule == unknown)
                try await place.storage.forget()
                #expect(try await place.signIn().secretRule == unknown)
                try await place.set(off)
                #expect(try await place.rule() == off)
            }
        }
    }

    @Test func bothErasedAreWrittenAgainFromTheCopy() async throws {
        try await place { place in
            try await place.set(on)
            (place.book[\.list], place.book[\.witness]) = (nil, nil)
            #expect(try await place.rule() == on)
            try place.storage.forget()
            #expect(try await place.signIn().secretRule == on)
        }
    }

    @Test func withoutTheCopyOrWithAnEditedOneNothingOpens() async throws {
        try await place { place in
            try await place.set(on)
            var text = Array(try Data(contentsOf: place.copy))
            text[text.count / 2] = text[text.count / 2] == 65 ? 66 : 65
            try Data(text).write(to: place.copy)
            await #expect(throws: (any Error).self) { try await place.open() }
            try FileManager.default.removeItem(at: place.copy)
            await #expect(throws: VaultError.damaged) { try await place.open() }
            #expect(try await place.signIn().secretRule == on)
        }
    }

    /// Only together with the older book and its witness would it be believed.
    @Test func anOlderCopyPutBackDoesNotSwitchItOff() async throws {
        for (before, expected) in [(nil, on), (off, unknown)] {
            try await place { place in
                if let before { try await place.set(before) }
                let old = try Data(contentsOf: place.copy)
                try await place.set(on)
                try old.write(to: place.copy)
                #expect(try await place.rule() == expected)
            }
        }
    }

    /// Sealed with the key of the vault, or with another: neither is a rule.
    @Test func aForgedRuleInTheBookCannotBeTrusted() async throws {
        for key in [nil, try SymmetricKeyPair.generate()] {
            try await place { place in
                try await place.set(on)
                place.book.book.keep(Data(try EncString.encrypt(off, with: key ?? place.key).description.utf8), of: place.account.id)
                #expect(try await place.rule() == unknown)
                try place.storage.forget()
                #expect(try await place.signIn().secretRule == unknown)
            }
        }
    }

    @Test func aServerHasNoSayInIt() async throws {
        try await place { place in
            let vault = try await place.open()
            var sync = try #require(try place.storage.sync(key: place.key))
            sync["secretRule"] = .string(String(decoding: on, as: UTF8.self))
            try await vault.adopt(sync, key: place.key, local: true)
            let found = try await place.rule()
            #expect(found == nil)
            try await vault.setSecretRule(on)
            sync["secretRule"] = .null
            try await vault.adopt(sync, key: place.key, local: true)
            #expect(try await place.rule() == on)
        }
    }

    // MARK: Out and back

    @Test func goesOverSigningOutAndIntoAnotherSlot() async throws {
        try await place { place in
            try await place.set(on)
            #expect(!String(decoding: place.book[\.list] ?? Data(), as: UTF8.self).contains(place.account.id))
            try await Vault(storage: place.storage, account: place.account).signOut()
            let other = VaultStorage(directory: place.storage.directory.appendingPathExtension("2"), keychain: .inMemory(), rules: place.book.book)
            defer { try? other.forget() }
            #expect(try await Place(storage: other, book: place.book, account: place.account, key: place.key).signIn().secretRule == on)
        }
    }

    /// `account.json` is open to everybody. Changed or gone, it neither loses the rule nor files it under another name.
    @Test func whatStandsInTheAccountFileDoesNotMatter() async throws {
        try await place { place in
            try place.edit(id: "other", server: .us)
            try await place.set(on)
            try place.edit(id: "third", server: Server(selfHosted: "https://vault.example.com"))
            #expect(try await place.rule() == on)
            try FileManager.default.removeItem(at: place.storage.directory.appending(path: "account.json"))
            // What `Shared.forget` does to a slot that is on no list.
            try place.storage.forget()
            #expect(try await place.signIn().secretRule == on)
        }
    }

    @Test func anotherAccountInTheSameSlotIsNotAsked() async throws {
        try await place { place in
            try await place.set(on)
            // An older version left this one behind.
            try place.storage.keychain.set(on, for: "rule")
            try place.storage.erase()
            let found = try await place.signIn(key: .generate(), id: "another").secretRule
            #expect(found == nil)
        }
    }

    @Test func anUnfinishedSignInLeavesNoQuestion() async throws {
        try await place { place in
            try place.storage.forget()
            let found = try await place.signIn().secretRule
            #expect(found == nil)
        }
    }

    @Test func aNewKeyOfTheAccountTakesItsRuleAlong() async throws {
        try await place { place in
            let vault = try await place.open(), key = try SymmetricKeyPair.generate()
            try await vault.setSecretRule(on)
            try await vault.adopt(LocalVault.empty(id: place.account.id, email: place.account.email), key: key, local: true)
            try place.storage.forget()
            #expect(try await place.signIn(key: key).secretRule == on)
            try place.storage.forget()
            #expect(try await place.signIn(key: .generate()).secretRule == unknown, "changed elsewhere")
        }
    }

    // MARK: When a place fails

    @Test func aFailedReadAsksForNowAndWritesNothing() async throws {
        for rule in [on, nil] {
            try await place { place in
                if let rule { try await place.set(rule) }
                let before = (place.book[\.list], place.book[\.witness])
                place.book[\.readFails] = true
                let vault = try await place.open()
                try await write(in: vault)
                #expect(await vault.secretRule == unknown)
                #expect(place.book[\.list] == before.0 && place.book[\.witness] == before.1)
                place.book[\.readFails] = false
                let found = try await place.rule()
                #expect(found == rule)
            }
        }
    }

    /// Set while the book cannot be read: what it holds of the other accounts is not written over.
    @Test func settingWhileTheBookCannotBeReadLosesNoOther() async throws {
        try await place { place in
            place.book.book.keep(Data("theirs".utf8), of: "other")
            let vault = try await place.open()
            place.book[\.readFails] = true
            try await vault.setSecretRule(on)
            #expect(await vault.secretRule == on)
            place.book[\.readFails] = false
            #expect(place.book.book.find("other") == .sealed(Data("theirs".utf8)))
            #expect(try await place.rule() == on)
        }
    }

    /// No vault is stopped by it: opening, signing in, a sync, a write and a new key go through, and the rule never becomes weaker.
    @Test func aFailedWriteStopsNothing() async throws {
        let failures: [@Sendable (Book) -> Void] = [{ $0[\.listFails] = true }, { $0[\.witnessFails] = true }, { ($0[\.listFails], $0[\.witnessFails]) = (true, true) }]
        for fail in failures {
            for before in [nil, off] {
                try await place { place in
                    if let before { try await place.set(before) }
                    fail(place.book)
                    let vault = try await place.open()
                    try await vault.setSecretRule(on)
                    try await write(in: vault)
                    #expect(await vault.secretRule == on)
                    try await vault.adopt(try #require(try place.storage.sync(key: place.key)), key: place.key, local: true)
                    let next = try await place.open()
                    #expect(try await next.snapshot().items.count == 1)
                    #expect([on, unknown].contains(await next.secretRule))
                    let key = try SymmetricKeyPair.generate()
                    try await next.adopt(LocalVault.empty(id: place.account.id, email: place.account.email), key: key, local: true)
                    #expect([on, unknown].contains(await next.secretRule))
                    let again = try await place.signIn(key: key)
                    #expect([on, unknown].contains(await again.secretRule))
                }
            }
        }
    }

    /// The copy itself cannot be written: the switch goes back, and the person is told by the error.
    @Test func whatCannotBeWrittenStaysAsItWas() async throws {
        try await place { place in
            try await place.set(off)
            let vault = try await place.open(), files = FileManager.default
            try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: place.storage.directory.path)
            defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: place.storage.directory.path) }
            await #expect(throws: (any Error).self) { try await vault.setSecretRule(on) }
            #expect(try await vault.snapshot().secretRule == off)
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: place.storage.directory.path)
            #expect(try await place.rule() == off)
        }
    }

    @Test func aVaultWithoutABookHasItsOwn() async throws {
        try await place { real in
            let storage = VaultStorage(directory: real.storage.directory.appendingPathExtension("0"), keychain: .inMemory())
            defer { try? storage.forget() }
            let false_ = try await Vault.createLocal(storage: storage, like: real.account, email: "me@x.org", password: "1471")
            try await false_.setSecretRule(on)
            let found = try await real.rule()
            #expect(found == nil)
            #expect(real.book[\.list] == nil)
            await false_.lock()
            try await false_.unlock(password: "1471")
            #expect(await false_.secretRule == on)
        }
    }

    @Test func aLockedVaultTakesNone() async throws {
        try await place { place in
            let vault = try await place.open()
            await vault.lock()
            await #expect(throws: VaultError.locked) { try await vault.setSecretRule(off) }
            #expect(await vault.secretRule == nil)
        }
    }
}

/// A new master password of keyward-server makes a new key. The rule goes with it, and a book that fails does not stop it halfway.
@Suite struct SecretRuleRekeyTests {
    private struct Rekeyed: Backend {
        let real: KeywardBackend
        func signIn(email: String, password: String, second: SecondFactor?, newDeviceCode: String?, known: Account?) async throws -> SignInStep { .newDevice }
        func sendTwoFactorEmail(email: String, password: String) async throws {}
        func refresh(_ tokens: Tokens) async throws -> Tokens { tokens }
        func sync(token: String) async throws -> JSON { .null }
        func call(_ method: String, _ path: [String], _ body: JSON?, token: String) async throws -> JSON {
            guard path == ["account", "rekey"] else { throw APIError.status(404) }
            return ["access_token": "new", "refresh_token": "new"]
        }
        func icon(domain: String, token: String) async throws -> Data? { nil }
        func banks(prefix: String, token: String) async throws -> JSON { .null }
        func bankIcon(_ id: String, token: String) async throws -> Data? { nil }
        func key(password: String, account: Account) throws -> SymmetricKeyPair { try real.key(password: password, account: account) }
        func cacheKey(_ key: SymmetricKeyPair) -> SymmetricKeyPair { real.cacheKey(key) }
        func open(_ sync: JSON, key: SymmetricKeyPair, account: Account) throws -> any VaultContents { try real.open(sync, key: key, account: account) }
    }

    @Test(arguments: [false, true]) func aNewPasswordIsTakenWhole(_ bookFails: Bool) async throws {
        let url = try #require(Bundle.module.url(forResource: "keyward-account", withExtension: "json", subdirectory: "Fixtures"))
        let fixture = try JSON.exact(Data(contentsOf: url)), server = Server(base: URL(string: "https://vault.example.com")!, kind: .keyward)
        let salt = try #require(fixture["kdf_salt"].text.flatMap { Data(base64Encoded: $0) }), password = try #require(fixture["password"].text)
        let account = Account(id: try #require(fixture["sync"]["profile"]["user_id"].text), email: try #require(fixture["email"].text), server: server,
                              kdf: .salted(iterations: 3, memoryKiB: 65_536, parallelism: 4, salt: salt), protectedKey: try #require(fixture["protected_private_key"].text), privateKey: nil)
        let book = Book(), backend = Rekeyed(real: KeywardBackend(server: server, deviceID: "d")), on = Data(#"{"isOn":true,"pause":300}"#.utf8)
        let storage = VaultStorage(directory: .temporaryDirectory.appending(path: UUID().uuidString), keychain: .inMemory(), rules: book.book)
        defer { try? storage.forget() }
        let expiry = Data(#"{"exp":4102444800}"#.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
        try storage.keychain.set(JSONEncoder().encode(Tokens(access: "a.\(expiry).c", refresh: "r")), for: "tokens")
        let vault = Vault(storage: storage, account: account, backend: backend)
        try await vault.adopt(fixture["sync"], key: backend.key(password: password, account: account))
        try await vault.setSecretRule(on)
        try await vault.setPIN("1470")

        (book[\.listFails], book[\.witnessFails]) = (bookFails, bookFails)
        _ = try await vault.changePassword(current: password, new: "a new long password")
        let tokens = try JSONDecoder().decode(Tokens.self, from: #require(try storage.keychain.get("tokens")))
        #expect(tokens.access == "new")
        #expect(await !vault.hasPIN)
        #expect(await vault.secretRule == on)
        let next = Vault(storage: storage, account: try #require(try storage.account()), backend: backend)
        try await next.unlock(password: "a new long password")
        #expect(await next.secretRule == (bookFails ? Data() : on))
        #expect(try await next.snapshot().items.count == 4)
    }
}
