import CryptoKit
import Foundation

// MARK: - Public types

public enum AccountChangeOutcome: Sendable {
    /// keyward-server: tokens updated, vault still unlocked, account updated.
    case stayedSignedIn
    /// Bitwarden: tokens invalidated; caller must call signOut then show sign-in.
    case needsRelogin
}

public struct AccountProfile: Sendable {
    public let email: String
    public let name: String?
    public let creationDate: String?
    public let twoFactorEnabled: Bool
    public let kdf: Kdf
    public let fingerprint: String?
    /// nil on non-keyward servers and on older servers that do not send the field.
    public let recoveryKey: RecoveryKeyState?
}

public struct TwoFactorMethod: Identifiable, Sendable {
    public let id: Int          // Bitwarden provider type number
    public let name: String
    public let enabled: Bool
}

public struct AuthenticatorSetup: Sendable {
    public let key: String
    public let otpauth: String
    let verification: JSON
}

public struct EmailTwoFactorSetup: Sendable {
    let email: String
    let verification: JSON
}

// MARK: - Vault account operations

extension Vault {

    /// The false vault has no server behind its account: it looks like one without a connection.
    private func online<T: Sendable>(_ work: @Sendable (any Backend, String) async throws -> T) async throws -> T {
        if local { throw APIError.unreachable("") }
        return try await authorized(work)
    }

    // MARK: Profile

    public func accountProfile() async throws -> AccountProfile {
        switch account.server.kind {
        case .bitwarden:
            let v = try await online { try await $0.call("GET", ["accounts", "profile"], nil, token: $1) }
            let email = v["email"].text ?? account.email
            let kdf = account.kdf
            return AccountProfile(email: email, name: v["name"].text, creationDate: v["creationDate"].text,
                                  twoFactorEnabled: v["twoFactorEnabled"].flag, kdf: kdf, fingerprint: nil, recoveryKey: nil)
        case .keyward:
            let v = try await online { try await $0.call("GET", ["account"], nil, token: $1) }
            return AccountProfile(email: v["email"].text ?? account.email, name: v["name"].text,
                                  creationDate: nil, twoFactorEnabled: false, kdf: account.kdf, fingerprint: nil,
                                  recoveryKey: RecoveryKeyState.from(v["recovery_key"]))
        }
    }

    // MARK: Two-factor (Bitwarden only)

    public func allTwoFactorMethods() async throws -> [TwoFactorMethod] {
        guard account.server.kind == .bitwarden else { return [] }
        let v = try await online { try await $0.call("GET", ["two-factor"], nil, token: $1) }
        return v["data"].array.compactMap { item in
            guard let kind = item["type"].int else { return nil }
            return TwoFactorMethod(id: kind, name: Self.twoFactorName(kind), enabled: item["enabled"].flag)
        }
    }

    private static func twoFactorName(_ kind: Int) -> String {
        switch kind {
        case 0: "Authenticator app"
        case 1: "Email"
        case 2: "Duo"
        case 3: "YubiKey"
        case 4: "U2F"
        case 7: "WebAuthn"
        default: "Method \(kind)"
        }
    }

    public func authenticatorSetup(password: String) async throws -> AuthenticatorSetup {
        let setup = try await twoFactorVerification("get-authenticator", bwPasswordHash(password))
        guard let key = setup.key.text, !key.isEmpty else { throw APIError.unreadable }
        let name = account.email.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? account.email
        return AuthenticatorSetup(key: key, otpauth: "otpauth://totp/Bitwarden:\(name)?secret=\(key)&issuer=Bitwarden", verification: setup.verification)
    }

    public func authenticatorEnable(password: String, setup: AuthenticatorSetup, code: String) async throws {
        let hash = try bwPasswordHash(password)
        _ = try await online {
            try await $0.call("PUT", ["two-factor", "authenticator"],
                              ["masterPasswordHash": .string(hash), "key": .string(setup.key), "token": .string(code),
                               "userVerificationToken": setup.verification], token: $1)
        }
    }

    /// The code goes out by email; the answer is what turns the method on together with that code.
    public func emailTwoFactorSend(password: String, email: String) async throws -> EmailTwoFactorSetup {
        let hash = try bwPasswordHash(password)
        let verification = try await twoFactorVerification("get-email", hash).verification
        _ = try await online {
            try await $0.call("POST", ["two-factor", "send-email"],
                              ["masterPasswordHash": .string(hash), "email": .string(email), "userVerificationToken": verification], token: $1)
        }
        return EmailTwoFactorSetup(email: email, verification: verification)
    }

    public func emailTwoFactorEnable(password: String, setup: EmailTwoFactorSetup, code: String) async throws {
        let hash = try bwPasswordHash(password)
        _ = try await online {
            try await $0.call("PUT", ["two-factor", "email"],
                              ["masterPasswordHash": .string(hash), "email": .string(setup.email), "token": .string(code),
                               "userVerificationToken": setup.verification], token: $1)
        }
    }

    /// Newer servers delete each method on its own; older ones have one call for all.
    public func twoFactorDisable(password: String, provider: Int) async throws {
        let hash = try bwPasswordHash(password)
        let method: String? = switch provider {
        case 0: "authenticator"
        case 1: "email"
        case 2: "duo"
        case 3: "yubikey"
        case 7: "webauthn"
        default: nil
        }
        if let method {
            let setup = try await twoFactorVerification("get-" + method, hash)
            do {
                _ = try await online {
                    try await $0.call("DELETE", ["two-factor", method] + (provider == 7 ? ["all"] : []),
                                      ["masterPasswordHash": .string(hash), "type": .int(Int64(provider)), "key": setup.key,
                                       "userVerificationToken": setup.verification], token: $1)
                }
                return
            } catch APIError.status(404) {}
        }
        _ = try await online {
            try await $0.call("PUT", ["two-factor", "disable"], ["masterPasswordHash": .string(hash), "type": .int(Int64(provider))], token: $1)
        }
    }

    private func twoFactorVerification(_ path: String, _ hash: String) async throws -> (key: JSON, verification: JSON) {
        let v = try await online { try await $0.call("POST", ["two-factor", path], ["masterPasswordHash": .string(hash)], token: $1) }
        let nested = v["authenticator"]
        return (v["key"].text == nil ? nested["key"] : v["key"],
                v["userVerificationToken"].text == nil ? nested["userVerificationToken"] : v["userVerificationToken"])
    }

    public func recoveryCode(password: String) async throws -> String {
        let hash = try bwPasswordHash(password)
        let v = try await online {
            try await $0.call("POST", ["two-factor", "get-recover"], ["masterPasswordHash": .string(hash)], token: $1)
        }
        guard let code = v["code"].text else { throw APIError.unreadable }
        return code
    }

    // MARK: Sessions

    public nonisolated var endsOneSession: Bool { backend.endsOneSession }

    /// This device first, then the ones seen last.
    public func sessions() async throws -> [Session] {
        try await online { try await $0.sessions(token: $1) }.sorted {
            $0.isCurrent != $1.isCurrent ? $0.isCurrent : ($0.seen ?? $0.began ?? .distantPast) > ($1.seen ?? $1.began ?? .distantPast)
        }
    }

    public func endSessions(_ ids: [String]) async throws {
        try await online { try await $0.endSessions(ids, token: $1) }
    }

    public func signOutEverywhere(password: String) async throws {
        let hash = try bwPasswordHash(password)
        _ = try await online {
            try await $0.call("POST", ["accounts", "security-stamp"], ["masterPasswordHash": .string(hash)], token: $1)
        }
        try signOut()
    }

    // MARK: Change password

    public func changePassword(current: String, new: String) async throws -> AccountChangeOutcome {
        guard new.count >= 12 else { throw APIError.refused("err.passwordShort") }
        switch account.server.kind {
        case .bitwarden:
            try await bwChangeKey(currentPassword: current, newPassword: new, kdf: account.kdf)
            try signOut()
            return .needsRelogin
        case .keyward:
            try await kwRekey(currentPassword: current, newPassword: new, kdf: account.kdf)
            return .stayedSignedIn
        }
    }

    // MARK: Change KDF

    public func changeKdf(password: String, kdf: Kdf) async throws -> AccountChangeOutcome {
        _ = try kdf.checked()
        switch account.server.kind {
        case .bitwarden:
            try await bwChangeKey(currentPassword: password, newPassword: password, kdf: kdf)
            try signOut()
            return .needsRelogin
        case .keyward:
            guard case .salted = kdf else { throw APIError.refused("err.kdfArgon2Iterations") }
            try await kwRekey(currentPassword: password, newPassword: password, kdf: kdf)
            return .stayedSignedIn
        }
    }

    // MARK: Change e-mail

    /// The server sends a code to the new address.
    public func requestEmailChange(to email: String, password: String) async throws {
        let email = try newAddress(email), hash = try bwPasswordHash(password)
        _ = try await online {
            try await $0.call("POST", ["accounts", "email-token"], ["masterPasswordHash": .string(hash), "newEmail": .string(email)], token: $1)
        }
    }

    /// The address is the salt of the master key, so the vault's key is wrapped anew. The key itself and the items stay as they are.
    public func changeEmail(to email: String, code: String, password: String) async throws {
        let email = try newAddress(email), hash = try bwPasswordHash(password), userKey = try unlocked(key).rawData()
        let kdf = account.kdf, master = try MasterKey.derive(password: password, email: email, kdf: kdf)
        let wrapped = try EncString.encrypt(userKey, with: master.stretch()).description
        // Opened the way the next sign-in will do it: a key that does not open there would lose the vault.
        let after = Account(id: account.id, email: email, server: account.server, kdf: kdf, protectedKey: wrapped, privateKey: account.privateKey)
        guard try backend.key(password: password, account: after).rawData() == userKey,
              try backend.key(password: password, account: account).rawData() == userKey else { throw VaultError.damaged }
        let body: JSON = ["masterPasswordHash": .string(hash), "newEmail": .string(email), "newMasterPasswordHash": .string(try master.passwordHash(password)),
                          "token": .string(code.trimmingCharacters(in: .whitespacesAndNewlines)), "key": .string(wrapped)]
        _ = try await online { try await $0.call("POST", ["accounts", "email"], body, token: $1) }
        // The server has accepted: what fails from here on must not read as if it had not.
        try? signOut()
    }

    /// Keyward's own server has no change of address.
    private func newAddress(_ email: String) throws -> String {
        guard account.server.kind == .bitwarden else { throw VaultError.notFound }
        return email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    // MARK: Purge

    /// Every personal item and folder, past the trash. Organizations stay as they are.
    public func purge(password: String) async throws {
        guard account.server.kind == .bitwarden else { throw VaultError.notFound }
        let hash = try bwPasswordHash(password)
        // The false vault answers as all the rest of it does: a server out of reach.
        if local { throw APIError.unreachable("") }
        try await write { _, call in _ = try await call("POST", ["ciphers", "purge"], ["masterPasswordHash": .string(hash)]) }
    }

    // MARK: Delete account

    public func deleteAccount(password: String) async throws {
        switch account.server.kind {
        case .bitwarden:
            let hash = try bwPasswordHash(password)
            _ = try await online {
                try await $0.call("POST", ["accounts", "delete"], ["masterPasswordHash": .string(hash)], token: $1)
            }
            try signOut()
        case .keyward:
            let hash = try kwAuthHash(password)
            do {
                _ = try await online {
                    try await $0.call("DELETE", ["account"], ["auth_hash": .string(hash)], token: $1)
                }
            } catch APIError.conflict { throw VaultError.onlyOwner }
            try signOut()
        }
    }

    // MARK: - Bitwarden helpers

    /// What the server takes as the master password. A wrong one is found here, before anything is sent.
    func passwordHash(_ password: String) throws -> String {
        switch account.server.kind {
        case .bitwarden: try bwPasswordHash(password)
        case .keyward: try kwAuthHash(password)
        }
    }

    /// Password hash as the Bitwarden server expects it: PBKDF2(masterKey, password, 1).
    private func bwPasswordHash(_ password: String) throws -> String {
        try backend.key(password: password, account: account) // local check first
        let master = try MasterKey.derive(password: password, email: account.email, kdf: account.kdf)
        return try master.passwordHash(password)
    }

    /// Re-wrap the user key with a new master key (new password, possibly new KDF), send to Bitwarden.
    private func bwChangeKey(currentPassword: String, newPassword: String, kdf: Kdf) async throws {
        let userKey = try unlocked(key)
        try check(password: currentPassword)
        let currentMaster = try MasterKey.derive(password: currentPassword, email: account.email, kdf: account.kdf)
        let currentHash = try currentMaster.passwordHash(currentPassword)
        let newMaster = try MasterKey.derive(password: newPassword, email: account.email, kdf: kdf)
        let newHash = try newMaster.passwordHash(newPassword)
        let newProtected = try EncString.encrypt(userKey.rawData(), with: newMaster.stretch())
        // Safety check: decrypt the new protected key and compare with current
        let verified = try EncString(newProtected.description).decrypt(with: newMaster.stretch())
        guard verified == userKey.rawData() else { throw APIError.refused("Key verification failed") }
        let kdfParams = bwKdfJSON(kdf)
        let body: JSON = [
            "masterPasswordHash": .string(currentHash),
            "newMasterPasswordHash": .string(newHash),
            "key": .string(newProtected.description),
            "authenticationData": .object([
                "salt": .string(account.email),
                "kdf": kdfParams,
                "masterPasswordAuthenticationHash": .string(newHash),
            ]),
            "unlockData": .object([
                "salt": .string(account.email),
                "kdf": kdfParams,
                "masterKeyWrappedUserKey": .string(newProtected.description),
            ]),
        ]
        let path: [String]
        switch kdf {
        case .pbkdf2, .argon2id:
            path = newPassword != currentPassword ? ["accounts", "password"] : ["accounts", "kdf"]
        case .salted:
            throw APIError.refused("Unsupported KDF type for Bitwarden")
        }
        _ = try await online { try await $0.call("POST", path, body, token: $1) }
    }

    private func bwKdfJSON(_ kdf: Kdf) -> JSON {
        switch kdf {
        case .pbkdf2(let iterations):
            return .object(["kdfType": .int(0), "iterations": .int(Int64(iterations))])
        case .argon2id(let iterations, let memory, let parallelism):
            return .object(["kdfType": .int(1), "iterations": .int(Int64(iterations)),
                            "memory": .int(Int64(memory)), "parallelism": .int(Int64(parallelism))])
        case .salted:
            return .null
        }
    }

    // MARK: - keyward-server helpers

    /// Auth hash as keyward-server expects it: HKDF(masterKey, "keyward:auth") base64.
    private func kwAuthHash(_ password: String) throws -> String {
        _ = try backend.key(password: password, account: account) // local check
        let master = try MasterKey.derive(password: password, email: account.email, kdf: account.kdf)
        return KeywardBackend.authHash(master)
    }

    /// Rekey on keyward-server: change password and/or KDF.
    private func kwRekey(currentPassword: String, newPassword: String, kdf: Kdf) async throws {
        let userKey = try unlocked(key)
        try check(password: currentPassword)
        guard let stored = try storage.sync(key: backend.cacheKey(userKey)) else { throw VaultError.damaged }
        let currentMaster = try MasterKey.derive(password: currentPassword, email: account.email, kdf: account.kdf)
        let currentHash = KeywardBackend.authHash(currentMaster)

        // For keyward-server, the KDF uses a fresh random salt.
        let newSalt = try Random.bytes(32)
        let newKdf: Kdf
        switch kdf {
        case .salted(let iters, let mem, let par, _):
            newKdf = try Kdf.salted(iterations: iters, memoryKiB: mem, parallelism: par, salt: newSalt).checked()
        case .argon2id(let iters, let mem, let par):
            // Convert argon2id memoryMiB to keyward's memoryKiB * 1024
            newKdf = try Kdf.salted(iterations: iters, memoryKiB: mem * 1024, parallelism: par, salt: newSalt).checked()
        default:
            throw APIError.refused("Unsupported KDF type for keyward-server")
        }

        let newMaster = try MasterKey.derive(password: newPassword, email: account.email, kdf: newKdf)
        let newAuthHash = KeywardBackend.authHash(newMaster)
        let newKey = KeywardBackend.unlockKey(newMaster)

        // Open current protected private key, re-seal with new key
        let privKeyBytes = try KeywardCrypto.open(account.protectedKey,
                                                   key: userKey.enc.withBytes { SymmetricKey(data: $0) },
                                                   aad: Data(account.id.utf8))
        // Safety check: decrypt verifies the wrap before we send anything
        guard privKeyBytes.count == 64 else { throw APIError.refused("Key verification failed") }
        let newProtectedKey = try KeywardCrypto.seal(privKeyBytes,
                                                      key: newKey.enc.withBytes { SymmetricKey(data: $0) },
                                                      aad: Data(account.id.utf8))
        // Verify the re-wrap
        let roundTrip = try KeywardCrypto.open(newProtectedKey,
                                                key: newKey.enc.withBytes { SymmetricKey(data: $0) },
                                                aad: Data(account.id.utf8))
        guard roundTrip == privKeyBytes else { throw APIError.refused("Key verification failed") }

        let deviceID = try storage.deviceID()
        let (kdfType, kdfMem, kdfIters, kdfPar): (String, UInt32, UInt32, UInt32)
        if case .salted(let i, let m, let p, _) = newKdf {
            (kdfType, kdfMem, kdfIters, kdfPar) = ("argon2id", m, i, p)
        } else {
            throw APIError.refused("Unsupported KDF type for keyward-server")
        }

        let body: JSON = [
            "current_auth_hash": .string(currentHash),
            "new_auth_hash": .string(newAuthHash),
            "new_kdf_salt": .string(newSalt.base64EncodedString()),
            "kdf": .object([
                "type": .string(kdfType),
                "memory": .int(Int64(kdfMem)),
                "iters": .int(Int64(kdfIters)),
                "parallel": .int(Int64(kdfPar)),
            ]),
            "new_protected_private_key": .string(newProtectedKey),
            "device_id": .string(deviceID),
        ]

        let resp = try await online { try await $0.call("POST", ["account", "rekey"], body, token: $1) }
        guard let newAccess = resp["access_token"].text, let newRefresh = resp["refresh_token"].text else {
            throw APIError.unreadable
        }

        // Update in memory and in storage
        let newAccount = Account(id: account.id, email: account.email, server: account.server,
                                 kdf: newKdf, protectedKey: newProtectedKey, privateKey: account.privateKey)
        self.account = newAccount
        try storage.saveAccount(newAccount)
        // The copy on the phone is sealed with a key made of this one.
        try adopt(stored, key: newKey)
        let newTokens = Tokens(access: newAccess, refresh: newRefresh)
        try storage.keychain.set(JSONEncoder().encode(newTokens), for: "tokens")
        // Clear biometric and PIN: they encoded the old key
        try? storage.keychain.remove("biometric")
        try? storage.keychain.remove("pin")
    }
}
