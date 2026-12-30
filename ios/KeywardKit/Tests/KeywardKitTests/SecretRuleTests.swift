import Foundation
import Testing
@testable import KeywardKit

/// Where the rule of confirming every show and copy lies, and what is left of it when somebody without the key was at the files.
@Suite struct SecretRuleTests {
    private let on = Data(#"{"isOn":true,"pause":0}"#.utf8), off = Data(#"{"isOn":false,"pause":300}"#.utf8), unknown = Data()

    private func place(_ work: (VaultStorage) async throws -> Void) async throws {
        let storage = VaultStorage(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), keychain: .inMemory())
        defer { try? storage.forget() }
        _ = try await made(storage)
        try await work(storage)
    }

    private func made(_ storage: VaultStorage) async throws -> Vault {
        let model = Account(id: "u", email: "e", server: .eu, kdf: .pbkdf2(iterations: 600_000), protectedKey: "", privateKey: nil)
        return try await Vault.createLocal(storage: storage, like: model, email: "me@x.org", password: "1470")
    }

    private func opened(_ storage: VaultStorage) async throws -> Vault {
        let vault = try Vault(storage: storage, account: #require(try storage.account()))
        try await vault.unlock(password: "1470")
        return vault
    }

    private func rule(_ storage: VaultStorage) async throws -> Data? { try await opened(storage).snapshot().secretRule }
    private func set(_ rule: Data, _ storage: VaultStorage) async throws { try await opened(storage).setSecretRule(rule) }
    private func copy(_ storage: VaultStorage) -> URL { storage.directory.appending(path: "vault.sealed") }
    private func beside(_ storage: VaultStorage) -> URL { storage.directory.appending(path: "rule.sealed") }

    @Test func neverSetIsNothingAndLeavesNoFile() async throws {
        try await place { storage in
            let found = try await rule(storage)
            #expect(found == nil)
            #expect(!FileManager.default.fileExists(atPath: beside(storage).path))
        }
    }

    @Test func whatWasSetIsThereAfterALockAndAWrite() async throws {
        try await place { storage in
            let vault = try await opened(storage)
            try await vault.setSecretRule(on)
            var draft = ItemDraft(new: .note)
            draft.name = "Note"
            try await vault.save(draft)
            #expect(try await vault.snapshot().secretRule == on)
            await vault.lock()
            #expect(await vault.secretRule == nil)
            #expect(try await rule(storage) == on)
            #expect(try await opened(storage).snapshot().items.count == 1)
            try await set(off, storage)
            #expect(try await rule(storage) == off)
        }
    }

    @Test func erasedBesideItStaysAndIsWrittenAgain() async throws {
        for (file, key) in [(true, false), (false, true), (true, true)] {
            try await place { storage in
                try await set(on, storage)
                if file { try FileManager.default.removeItem(at: beside(storage)) }
                if key { try storage.keychain.remove("rule") }
                #expect(file && key || storage.sealedSecretRule() != nil, "enough for an account that leaves while it is locked")
                #expect(try await rule(storage) == on)
                #expect(storage.hasWholeSecretRule)
            }
        }
    }

    /// All files of the account are gone, and a person signs in with the same key.
    @Test func erasedWithAllFilesItComesBackWithTheSignIn() async throws {
        try await place { storage in
            try await set(on, storage)
            let account = try #require(try storage.account()), key = try #require(await opened(storage).key)
            try FileManager.default.removeItem(at: storage.directory)
            try storage.saveAccount(account)
            try await Vault(storage: storage, account: account).adopt(LocalVault.empty(id: account.id, email: account.email), key: key, local: true)
            #expect(try await rule(storage) == on)
        }
    }

    @Test func signingInOverTheCopyAloneTakesItsRule() async throws {
        try await place { storage in
            try await set(on, storage)
            let account = try #require(try storage.account()), key = try #require(await opened(storage).key)
            try FileManager.default.removeItem(at: beside(storage))
            try storage.keychain.remove("rule")
            try await Vault(storage: storage, account: account).adopt(LocalVault.empty(id: account.id, email: account.email), key: key, local: true)
            #expect(try await rule(storage) == on)
        }
    }

    /// A text of the vault is sealed with the key of the vault, and anybody may have written it.
    @Test func anotherSealedTextIsNotARule() async throws {
        try await place { storage in
            try await set(on, storage)
            let vault = try await opened(storage), key = try #require(await vault.key)
            try await vault.setSecretRule(sealed: Data(EncString.encrypt(off, with: key).description.utf8))
            #expect(await vault.secretRule == unknown)
        }
    }

    @Test func withoutTheCopyNothingOpens() async throws {
        try await place { storage in
            try await set(on, storage)
            try FileManager.default.removeItem(at: copy(storage))
            await #expect(throws: VaultError.damaged) { try await opened(storage) }
        }
    }

    @Test func anEditedCopyDoesNotOpen() async throws {
        try await place { storage in
            try await set(on, storage)
            var text = Array(try Data(contentsOf: copy(storage)))
            text[text.count / 2] = text[text.count / 2] == 65 ? 66 : 65
            try Data(text).write(to: copy(storage))
            await #expect(throws: (any Error).self) { try await opened(storage) }
        }
    }

    @Test func editedBesideItCannotBeTrusted() async throws {
        for forged in [Data(), off, Data("2.a|b|c".utf8), try Data(EncString.encrypt(off, with: .generate()).description.utf8)] {
            try await place { storage in
                try await set(on, storage)
                try forged.write(to: beside(storage))
                #expect(try await rule(storage) == unknown)
            }
        }
    }

    /// Only both together, taken before it was switched on, bring the old one back.
    @Test func anOlderCopyPutBackCannotBeTrusted() async throws {
        for before in [nil, off] {
            try await place { storage in
                if let before { try await set(before, storage) }
                let old = try Data(contentsOf: copy(storage))
                try await set(on, storage)
                try old.write(to: copy(storage))
                #expect(try await rule(storage) == unknown)
            }
        }
    }

    @Test func untrustedStaysSoUntilItIsSetAnew() async throws {
        try await place { storage in
            try await set(on, storage)
            try off.write(to: beside(storage))
            let vault = try await opened(storage)
            var draft = ItemDraft(new: .note)
            draft.name = "Note"
            try await vault.save(draft)
            #expect(try await rule(storage) == unknown)
            try await set(off, storage)
            #expect(try await rule(storage) == off)
        }
    }

    @Test func aServerHasNoSayInIt() async throws {
        try await place { storage in
            let vault = try await opened(storage), key = try #require(await vault.key)
            var sync = try #require(try storage.sync(key: key))
            sync["secretRule"] = .string(String(decoding: on, as: UTF8.self))
            try await vault.adopt(sync, key: key, local: true)
            #expect(try await rule(storage) == nil)
            try await vault.setSecretRule(on)
            sync["secretRule"] = .null
            try await vault.adopt(sync, key: key, local: true)
            #expect(try await rule(storage) == on)
        }
    }

    /// The whole way out and back: `KeptRules` holds it still sealed.
    @Test func goesOverSigningOutWhileLocked() async throws {
        try await place { storage in
            try await set(on, storage)
            let account = try #require(try storage.account()), key = try #require(await opened(storage).key)
            var kept = KeptRules(stored: nil)
            kept.keep(storage.sealedSecretRule(), of: account)
            #expect(!"\(kept.stored ?? [:])".contains("isOn"))
            try storage.forget()
            #expect(storage.sealedSecretRule() == nil)

            var read = KeptRules(stored: kept.stored)
            let taken = read.take(for: account), sealed = try #require(taken)
            let back = try Vault(storage: storage, account: account)
            try await back.adopt(LocalVault.empty(id: account.id, email: account.email), key: key, local: true)
            #expect(await back.secretRule == nil)
            try await back.setSecretRule(sealed: sealed)
            #expect(try await back.snapshot().secretRule == on)
            for forged in [off, Data(), Data("x".utf8)] {
                try await back.setSecretRule(sealed: forged)
                #expect(await back.secretRule == unknown)
            }
        }
    }

    @Test func signingInOverWhatWasLeftTakesItsRule() async throws {
        try await place { storage in
            try await set(on, storage)
            let account = try #require(try storage.account()), key = try #require(await opened(storage).key)
            for (key, expected) in [(key, on), (try SymmetricKeyPair.generate(), unknown)] {
                try FileManager.default.removeItem(at: copy(storage))
                let again = try Vault(storage: storage, account: account)
                try await again.adopt(LocalVault.empty(id: account.id, email: account.email), key: key, local: true)
                #expect(await again.secretRule == expected)
            }
        }
    }

    @Test func aFalseVaultHasItsOwn() async throws {
        try await place { real in
            try await place { false_ in
                try await set(on, false_)
                #expect(try await rule(real) == nil)
                #expect(try await rule(false_) == on)
            }
        }
    }

    @Test func aLockedVaultTakesNone() async throws {
        try await place { storage in
            let vault = try await opened(storage)
            await vault.lock()
            await #expect(throws: VaultError.locked) { try await vault.setSecretRule(off) }
            #expect(await vault.secretRule == nil)
        }
    }
}
