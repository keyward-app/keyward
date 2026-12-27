import Foundation
import Testing
@testable import KeywardKit

/// Against a real keyward-server. `node recovery_live.mjs <server repo> <server>` registers an account
/// with one item for every way the answer of a recovery can get lost, and runs these.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["KW_RECOVERY_LIVE"] != nil))
struct RecoveryLiveTests {
    struct Case: Decodable, Sendable, CustomTestStringConvertible {
        let name: String
        /// The server through a proxy that spoils the answer.
        let server, email, password, item, value: String
        var testDescription: String { name }
    }

    private static let all = (ProcessInfo.processInfo.environment["KW_RECOVERY_LIVE"]?.data(using: .utf8))
        .map { try! JSONDecoder().decode([Case].self, from: $0) } ?? []
    /// The last account is kept for `aPhraseOfAnotherAccountChangesNothing`.
    static let cases = Array(all.dropLast())

    private func storage() -> VaultStorage {
        let id = UUID().uuidString
        return VaultStorage(directory: FileManager.default.temporaryDirectory.appending(path: id),
                            keychain: Keychain(service: "test.keyward.recovery.\(id)", accessGroup: nil))
    }

    private func signIn(_ storage: VaultStorage, _ c: Case, _ password: String) async throws -> Vault {
        guard case .done(let vault) = try await Vault.signIn(storage: storage, server: Server(selfHosted: c.server), email: c.email, password: password)
        else { throw VaultError.damaged }
        return vault
    }

    @Test(arguments: cases) func fromAForgottenPasswordToEveryItem(_ c: Case) async throws {
        let phone = storage(), other = storage()
        defer { try? phone.forget(); try? other.forget() }
        let server = try Server(selfHosted: c.server)
        let vault = try await signIn(phone, c, c.password)

        // Created twice with the same words: what a phone does after a lost answer.
        let phrase = try RecoveryPhrase.random()
        for _ in 0..<2 {
            let made = try await vault.createRecoveryKey(phrase: phrase, password: c.password, secondFactorCode: nil, replacePending: nil)
            #expect(made.state == "pending")
        }
        // Another phrase does not take the place of the waiting one silently.
        await #expect { _ = try await vault.createRecoveryKey(phrase: .random(), password: c.password, secondFactorCode: nil, replacePending: nil) }
            throws: { if case RecoveryFlowError.pendingExists = $0 { true } else { false } }
        await #expect { try await vault.confirmRecoveryKey(phrase: .random()) }
            throws: { if case RecoveryFlowError.phraseMismatch = $0 { true } else { false } }
        for _ in 0..<2 { try await vault.confirmRecoveryKey(phrase: phrase) }

        await #expect { _ = try await Vault.account(of: .random(), storage: phone, server: server) }
            throws: { if case RecoveryFlowError.phraseUnknown = $0 { true } else { false } }
        #expect(try await Vault.account(of: phrase, storage: phone, server: server) == c.email)

        for name in ["pin", "biometric"] { try phone.keychain.set(Data("old".utf8), for: name) }
        let next = "a new password \(UUID().uuidString)"
        let recovered = try await Vault.recover(storage: phone, server: server, phrase: phrase, newPassword: next)
        #expect(try await recovered.snapshot().items.first { $0.id == c.item }?.value("password") == c.value)
        for name in ["pin", "biometric"] { #expect(try phone.keychain.get(name) == nil) }

        _ = try await signIn(other, c, next)
        await #expect(throws: APIError.badPassword) { try await signIn(other, c, c.password) }
    }

    @Test func aPhraseOfAnotherAccountChangesNothing() async throws {
        let theirs = try #require(Self.all.last)
        let phone = storage(), other = storage()
        defer { try? phone.forget(); try? other.forget() }
        let vault = try await signIn(other, theirs, theirs.password)
        let phrase = try RecoveryPhrase.random()
        _ = try await vault.createRecoveryKey(phrase: phrase, password: theirs.password, secondFactorCode: nil, replacePending: nil)
        try phone.saveAccount(Account(id: UUID().uuidString.lowercased(), email: "me@example.com", server: try await Server(selfHosted: theirs.server).identified(),
                                      kdf: .salted(iterations: 3, memoryKiB: 65_536, parallelism: 4, salt: Data(count: 16)), protectedKey: "", privateKey: nil))
        await #expect { _ = try await Vault.recover(storage: phone, server: Server(selfHosted: theirs.server), phrase: phrase, newPassword: "a new password 123") }
            throws: { if case RecoveryFlowError.otherAccount(theirs.email) = $0 { true } else { false } }
        _ = try await signIn(other, theirs, theirs.password)
    }
}
