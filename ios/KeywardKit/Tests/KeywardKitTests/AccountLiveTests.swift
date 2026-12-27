import Foundation
import Testing
@testable import KeywardKit

/// On a throwaway account only: `KW_ACCOUNT_SERVER=… KW_ACCOUNT_EMAIL=… KW_ACCOUNT_PASSWORD=… swift test --filter AccountLive`
@Suite(.enabled(if: ProcessInfo.processInfo.environment["KW_ACCOUNT_SERVER"] != nil)) struct AccountLiveTests {
    @Test func theAccountChangesAndTheVaultStillOpens() async throws {
        let env = ProcessInfo.processInfo.environment
        let email = env["KW_ACCOUNT_EMAIL"]!, first = env["KW_ACCOUNT_PASSWORD"]!, second = "another-long-password-1"
        let server = try await Server(selfHosted: env["KW_ACCOUNT_SERVER"]!).identified()
        let id = UUID().uuidString
        let storage = VaultStorage(directory: FileManager.default.temporaryDirectory.appending(path: id), keychain: Keychain(service: "test.keyward.\(id)", accessGroup: nil))
        defer { try? storage.forget() }
        func enter(_ password: String, _ code: SecondFactor? = nil) async throws -> Vault {
            guard case .done(let vault) = try await Vault.signIn(storage: storage, server: server, email: email, password: password, second: code) else {
                throw VaultError.damaged
            }
            return vault
        }

        var vault = try await enter(first)
        var draft = ItemDraft(new: .login)
        draft.name = "Kept"
        draft.values = ["password": "s3cret"]
        let item = try await vault.save(draft)
        if server.kind == .bitwarden {
            #expect((try await vault.item(item).record as? BitwardenRecord)?.raw["key"].text != nil, "a key of its own")
        }
        do {
            let id = try await vault.createOrganization("Band", collection: "General")
            let made = try await vault.snapshot(), place = try #require(made.collections.first { $0.organizationID == id })
            #expect(made.organizations.first { $0.id == id }.map { $0.name == "Band" && $0.isOwned } == true && place.name == "General" && !place.readOnly)
            var shared = ItemDraft(new: .login, organizationID: id, collectionIDs: [place.id])
            shared.name = "Shared"
            shared.values = ["password": "ours"]
            let item = try await vault.save(shared)
            #expect(try await vault.item(item).value("password") == "ours")
            await #expect(throws: APIError.badPassword) { try await vault.deleteOrganization(id, password: "wrong-password-1") }
            try await vault.deleteOrganization(id, password: first)
            let left = try await vault.snapshot()
            #expect(!left.organizations.contains { $0.id == id } && !left.items.contains { $0.id == item } && left.items.contains { $0.name == "Kept" })
        }

        func opens(_ why: Comment) async throws { #expect(try await vault.item(item).value("password") == "s3cret", why) }

        do {
            var brought = try VaultFile.read(VaultFile.write(await vault.snapshot(), password: "file"), password: "file").filter { $0.draft.name == "Kept" }
            brought[0].draft.name = "Brought"
            brought[0].folder = "From a file"
            try await vault.add(brought)
            let now = try await vault.snapshot(), made = try #require(now.items.first { $0.name == "Brought" })
            #expect(made.value("password") == "s3cret" && now.folders.first { $0.id == made.folderID }?.name == "From a file")
        }

        await #expect(throws: APIError.badPassword) { try await vault.changePassword(current: "wrong-password-1", new: second) }
        try await opens("a wrong password changes nothing")

        func after(_ outcome: AccountChangeOutcome, _ password: String) async throws {
            if case .needsRelogin = outcome { vault = try await enter(password) } else {
                // As after a restart without a connection: only what is on the phone.
                vault = try Vault(storage: storage, account: try #require(try storage.account()))
                try await vault.unlock(password: password)
                try await opens("the copy on the phone")
                try await vault.sync()
            }
        }
        try await after(vault.changePassword(current: first, new: second), second)
        try await opens("a new password")
        let now = try #require(try storage.account()).kdf
        let next: Kdf = if case .salted(let i, let m, let p, let salt) = now { .salted(iterations: i + 1, memoryKiB: m, parallelism: p, salt: salt) }
            else { .argon2id(iterations: 3, memoryMiB: 64, parallelism: 4) }
        try await after(vault.changeKdf(password: second, kdf: next), second)
        try await opens("a new KDF")
        #expect(try storage.account()?.kdf != now)

        if server.kind == .bitwarden {
            #expect(try await vault.sessions().contains { $0.isCurrent }, "this phone is in the list")
            let setup = try await vault.authenticatorSetup(password: second)
            let code = try #require(TOTP(setup.key)).code()
            try await vault.authenticatorEnable(password: second, setup: setup, code: code)
            #expect(try await vault.allTwoFactorMethods().contains { $0.id == 0 && $0.enabled })
            #expect(try await !vault.recoveryCode(password: second).isEmpty)
            try await vault.twoFactorDisable(password: second, provider: 0)
            #expect(try await !vault.allTwoFactorMethods().contains { $0.enabled })
            try await vault.signOutEverywhere(password: second)
            vault = try await enter(second)
            try await opens("after signing out everywhere")
        }
        try await vault.deleteAccount(password: second)
        await #expect(throws: (any Error).self) { try await enter(second) }
    }
}
