#if os(macOS)
import Foundation
import Testing
@testable import KeywardDesk
@testable import KeywardKit

/// What a trial version left in the plain settings, on its way into the vault.
@Suite struct PlainRulesTests {
    private let on = SecretRule(isOn: true, pause: 300), off = SecretRule(isOn: false, pause: 300)

    private func place(rules: RuleBook? = nil, _ work: (UserDefaults, Vault, Account, URL) async throws -> Void) async throws {
        let name = "app.keyward.tests.\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: name))
        let storage = VaultStorage(directory: .temporaryDirectory.appending(path: name), keychain: .inMemory(), rules: rules)
        defer { defaults.removePersistentDomain(forName: name); try? storage.forget() }
        let model = Account(id: "u", email: "e", server: .eu, kdf: .pbkdf2(iterations: 600_000), protectedKey: "", privateKey: nil)
        let vault = try await Vault.createLocal(storage: storage, like: model, email: "me@x.org", password: "1470")
        try await work(defaults, vault, #require(try storage.account()), storage.directory)
    }

    @Test func isTakenOnceAndOnlySwitchesOn() async throws {
        try await place { defaults, vault, account, _ in
            defaults.set(off.stored, forKey: "secretRule")
            try await PlainRules(defaults).take("secretRule", of: account, into: vault)
            #expect(await vault.secretRule == nil)
            #expect(defaults.object(forKey: "secretRule") == nil)
            defaults.set(on.stored, forKey: "secretRule")
            try await PlainRules(defaults).take("secretRule", of: account, into: vault)
            #expect(await vault.secretRule == on.stored)
            for plain in [off, .strictest] {
                defaults.set(plain.stored, forKey: "secretRule")
                try await PlainRules(defaults).take("secretRule", of: account, into: vault)
                #expect(await vault.secretRule == on.stored)
                #expect(defaults.object(forKey: "secretRule") == nil)
            }
        }
    }

    /// Signed out while it was still locked, right after the update: the setting goes with the slot.
    @Test func goesOverASignOutBeforeTheFirstUnlock() async throws {
        try await place { defaults, vault, account, _ in
            defaults.set(on.stored, forKey: "secretRule.2")
            PlainRules(defaults).keep("secretRule.2", of: account)
            defaults.removeObject(forKey: "secretRule.2")
            PlainRules(defaults).keep("secretRule.2", of: account)
            try await PlainRules(defaults).take("secretRule", of: nil, into: vault)
            #expect(await vault.secretRule == nil, "the false vault leaves it where it is")
            try await PlainRules(defaults).take("secretRule", of: account, into: vault)
            #expect(await vault.secretRule == on.stored)
            #expect(defaults.object(forKey: "keptRules") == nil)
        }
    }

    @Test func staysWhileTheBookCannotBeRead() async throws {
        struct Failure: Error {}
        let book = RuleBook(list: .init { nil } set: { _ in }, witness: .init { throw Failure() } set: { _ in })
        try await place(rules: book) { defaults, vault, account, _ in
            await vault.lock()
            try await vault.unlock(password: "1470")
            defaults.set(on.stored, forKey: "secretRule")
            try await PlainRules(defaults).take("secretRule", of: account, into: vault)
            #expect(SecretRule(stored: await vault.secretRule) == .strictest)
            #expect(defaults.data(forKey: "secretRule") == on.stored)
        }
    }

    /// The vault cannot be written: it asks all the same, and the next opening tries again.
    @Test func staysAndAsksWhenItCannotBeTaken() async throws {
        try await place { defaults, vault, account, folder in
            defaults.set(on.stored, forKey: "secretRule")
            let files = FileManager.default
            try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
            defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
            await #expect(throws: (any Error).self) { try await PlainRules(defaults).take("secretRule", of: account, into: vault) }
            #expect(SecretRule(stored: await vault.secretRule) == .strictest)
            #expect(defaults.data(forKey: "secretRule") == on.stored)
        }
    }
}
#endif
