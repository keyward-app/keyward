import CryptoKit
import Foundation

// MARK: - Public types

/// State of the recovery phrase as reported by the profile.
/// Absent on older servers (treat as not set up).
public struct RecoveryKeyState: Sendable, Equatable {
    public enum Status: String, Sendable, Equatable {
        case missing, pending, active
    }
    public let status: Status
    /// ID of the confirmed (working) row; nil when missing.
    public let id: String?
    /// ISO-8601 when it was confirmed; nil when missing or pending.
    public let confirmedAt: String?
    /// ID of the pending (not yet confirmed) row.
    public let pendingId: String?
    /// ISO-8601 when the pending row was created.
    public let pendingSince: String?

    public var confirmed: Date? { confirmedAt.flatMap { Session.date(.string($0)) } }

    static func from(_ json: JSON) -> RecoveryKeyState? {
        guard let raw = json["state"].text, let status = Status(rawValue: raw) else { return nil }
        return RecoveryKeyState(
            status: status,
            id: json["id"].text,
            confirmedAt: json["confirmed_at"].text,
            pendingId: json["pending_id"].text,
            pendingSince: json["pending_since"].text
        )
    }
}

/// One row from GET /account/recovery-key; used for confirm.
public struct RecoveryKeyRow: Sendable {
    public let id: String
    public let state: String
    public let createdAt: String
    public let confirmedAt: String?
    /// hex of SHA-256(recovery_auth)
    public let authHash: String
    public let blob: String
    public let recoveryPublicKey: String
    public let recoveryPublicKeySig: String
}

/// Account info returned by /recovery/open.
public struct RecoveryOpenResult: Sendable {
    public let userID: String
    public let email: String
    public let blob: String
    /// Signed envelope: 0x01 || x25519_pub(32) || ed25519_sig(64) = 97 bytes.
    public let publicKeyEnvelope: String
    /// Bare 32-byte Ed25519 public key (base64).
    public let identityPublicKey: String
    public let recoveryPublicKey: String
    public let recoveryPublicKeySig: String
    public let state: String
    /// One-time nonce (base64); must be passed verbatim to /recovery/finish.
    public let nonce: String
}

/// Returned by POST /account/recovery-key (create).
public struct RecoveryKeyCreated: Sendable {
    public let id: String
    public let state: String
}

// MARK: - Flow errors

public enum RecoveryFlowError: Error {
    /// No account has this phrase.
    case phraseUnknown
    /// The phrase being checked was replaced meanwhile.
    case phraseGone
    /// A valid phrase, but not the one being checked.
    case phraseMismatch
    /// Another device has made a phrase that nobody has checked yet.
    case pendingExists
    case expired
    /// The phrase is of another account than the one on this screen.
    case otherAccount(String)
    /// What the server keeps for the phrase is not what this device sent.
    case envelopeInvalid
    /// The answer was lost, and so was the sign-in that would have told whether the new password is set.
    case maybeSaved(any Error)
    /// The new password is set, but signing in with it failed.
    case savedNotSignedIn(any Error)

    /// The server's own codes for a phrase.
    init?(code: String?) {
        switch code {
        case "recovery_unknown": self = .phraseUnknown
        case "recovery_key_gone": self = .phraseGone
        case "recovery_mismatch": self = .phraseMismatch
        case "recovery_pending_exists": self = .pendingExists
        case "recovery_nonce_invalid": self = .expired
        default: return nil
        }
    }
}

// MARK: - API calls

extension KeywardAPI {

    func recoveryOpen(auth: String) async throws -> RecoveryOpenResult {
        let v = try await call("POST", ["recovery", "open"], ["recovery_auth": .string(auth)])
        guard let userID = v["user_id"].text, let email = v["email"].text,
              let blob = v["blob"].text, let pub = v["public_key"].text,
              let identity = v["identity_public_key"].text, let nonce = v["nonce"].text,
              let recPub = v["recovery_public_key"].text, let recSig = v["recovery_public_key_sig"].text,
              let state = v["state"].text
        else { throw APIError.unreadable }
        return RecoveryOpenResult(
            userID: userID, email: email, blob: blob, publicKeyEnvelope: pub,
            identityPublicKey: identity, recoveryPublicKey: recPub,
            recoveryPublicKeySig: recSig, state: state, nonce: nonce
        )
    }

    func listRecoveryKeys(token: String) async throws -> [RecoveryKeyRow] {
        let v = try await call("GET", ["account", "recovery-key"], nil, token: token)
        guard case .array(let arr) = v else { throw APIError.unreadable }
        return try arr.map { item -> RecoveryKeyRow in
            guard let id = item["id"].text, let state = item["state"].text,
                  let created = item["created_at"].text, let hash = item["auth_hash"].text,
                  let blob = item["blob"].text, let pub = item["recovery_public_key"].text,
                  let sig = item["recovery_public_key_sig"].text
            else { throw APIError.unreadable }
            return RecoveryKeyRow(id: id, state: state, createdAt: created,
                                  confirmedAt: item["confirmed_at"].text,
                                  authHash: hash, blob: blob,
                                  recoveryPublicKey: pub, recoveryPublicKeySig: sig)
        }
    }

    func createRecoveryKey(body: JSON, token: String) async throws -> RecoveryKeyCreated {
        let v = try await call("POST", ["account", "recovery-key"], body, token: token)
        guard let id = v["id"].text, let state = v["state"].text else { throw APIError.unreadable }
        return RecoveryKeyCreated(id: id, state: state)
    }

    func confirmRecoveryKey(id: String, recoveryAuth: String, token: String) async throws {
        _ = try await call("POST", ["account", "recovery-key", "confirm"],
                           ["id": .string(id), "recovery_auth": .string(recoveryAuth)],
                           token: token)
    }
}

// MARK: - Crypto helpers

/// Open the recovery blob without an expected-public-key check.
/// Only verifies that the decrypted identity key matches the server's identity_public_key.
/// Rule 4: a bad envelope does NOT block recovery.
func openRecoveryBlob(phrase: RecoveryPhrase, opened: RecoveryOpenResult) throws -> AccountKeys {
    guard let blobData = Data(base64Encoded: opened.blob), blobData.count == 93, blobData[0] == 0x01 else {
        throw CryptoError.malformed
    }
    let aad = Data(("keyward:recovery:v1:" + opened.userID.lowercased()).utf8)
    let nonce = Data(blobData[1..<13])
    let ct = Data(blobData[13..<77])
    let tag = Data(blobData[77..<93])
    var pair: Data
    do {
        pair = try AES.GCM.open(
            .init(nonce: try .init(data: nonce), ciphertext: ct, tag: tag),
            using: phrase.enc.withBytes { SymmetricKey(data: $0) },
            authenticating: aad
        )
    } catch { throw CryptoError.macMismatch }
    defer { pair.resetBytes(in: 0..<pair.count) }
    guard pair.count == 64 else { throw CryptoError.badKeyLength(pair.count) }
    let keys = try AccountKeys(box: .init(rawRepresentation: pair.prefix(32)),
                               identity: .init(rawRepresentation: pair.suffix(32)))
    guard let serverIdentityBytes = Data(base64Encoded: opened.identityPublicKey),
          keys.identity.publicKey.rawRepresentation == serverIdentityBytes
    else { throw RecoveryError.keysDiffer }
    return keys
}

// MARK: - Vault recovery flows

extension Vault {

    // MARK: Create

    /// Creates (or silently re-creates with the same phrase) a recovery key.
    /// Reusing the same phrase on retry is safe; the server deduplicates by auth_hash.
    public func createRecoveryKey(
        phrase: RecoveryPhrase,
        password: String,
        secondFactorCode: String?,
        replacePending: String?
    ) async throws -> RecoveryKeyCreated {
        guard account.server.kind == .keyward,
              let kw = backend as? KeywardBackend else { throw APIError.refused("err.unsupportedByServer") }

        let kdf = try await kw.api.prelogin(email: account.email).checked(against: account.kdf)
        let master = try MasterKey.derive(password: password, email: account.email, kdf: kdf)
        let authHash = KeywardBackend.authHash(master)

        let encKey = try unlocked(key)
        let pair = try KeywardCrypto.open(account.protectedKey,
                                           key: encKey.enc.withBytes { SymmetricKey(data: $0) },
                                           aad: Data(account.id.utf8))
        let keys = try AccountKeys(box: .init(rawRepresentation: pair.prefix(32)),
                                   identity: .init(rawRepresentation: pair.suffix(32)))

        let blob = try phrase.seal(keys, userID: account.id)
        let (recPub, recSig) = try phrase.signedPublicKey(keys, userID: account.id)

        var bodyDict: [String: JSON] = [
            "auth_hash": .string(authHash),
            "recovery_auth": .string(phrase.auth),
            "blob": .string(blob),
            "recovery_public_key": .string(recPub),
            "recovery_public_key_sig": .string(recSig),
        ]
        if let code = secondFactorCode, !code.isEmpty { bodyDict["second_factor_code"] = .string(code) }
        if let pending = replacePending { bodyDict["replace_pending"] = .string(pending) }
        let body: JSON = .object(bodyDict)

        return try await authorized { _, token in try await kw.api.createRecoveryKey(body: body, token: token) }
    }

    // MARK: Confirm

    /// Confirms a pending recovery key: finds the row by phrase's auth_hash, opens the blob,
    /// verifies the envelope (rule 4: bad envelope stops confirm), then confirms.
    public func confirmRecoveryKey(phrase: RecoveryPhrase) async throws {
        guard account.server.kind == .keyward,
              let kw = backend as? KeywardBackend else { throw APIError.refused("err.unsupportedByServer") }

        let authHashHex = phrase.authHashHex
        let rows = try await authorized { _, token in try await kw.api.listRecoveryKeys(token: token) }
        guard let row = rows.first(where: { $0.authHash == authHashHex }) else { throw RecoveryFlowError.phraseMismatch }
        // An active phrase with another one waiting is the old paper; alone, it is the new one whose answer was lost.
        let pending = row.state == "pending"
        guard pending || rows.count == 1 else { throw RecoveryFlowError.phraseMismatch }

        let encKey = try unlocked(key)
        let pair = try KeywardCrypto.open(account.protectedKey,
                                           key: encKey.enc.withBytes { SymmetricKey(data: $0) },
                                           aad: Data(account.id.utf8))
        let keys = try AccountKeys(box: .init(rawRepresentation: pair.prefix(32)),
                                   identity: .init(rawRepresentation: pair.suffix(32)))
        let known = AccountKeys.Public(box: keys.box.publicKey.rawRepresentation,
                                       identity: keys.identity.publicKey.rawRepresentation)
        _ = try phrase.open(row.blob, userID: account.id, expecting: known)

        // Rule 4: recovery_public_key must match our box key and its signature must verify.
        // recovery_public_key is a bare 32-byte X25519 key (base64), NOT the 97-byte envelope.
        // recovery_public_key_sig is over "keyward:recovery:pub:v1" || user_id || box_pub.
        let boxPubB64 = try phrase.boxKey.publicKey.rawRepresentation.base64EncodedString()
        guard row.recoveryPublicKey == boxPubB64 else { throw RecoveryFlowError.envelopeInvalid }
        guard let sigBytes = Data(base64Encoded: row.recoveryPublicKeySig),
              keys.identity.publicKey.isValidSignature(sigBytes, for: (try phrase.publicKeyMessage(userID: account.id)))
        else { throw RecoveryFlowError.envelopeInvalid }

        guard pending else { return }
        try await authorized { _, token in
            try await kw.api.confirmRecoveryKey(id: row.id, recoveryAuth: phrase.auth, token: token)
        }
    }

    // MARK: Recover (forgot password)

    /// Whose phrase it is. Nothing changes on the server or here.
    public static func account(of phrase: RecoveryPhrase, storage: VaultStorage, server: Server) async throws -> String {
        try await opened(phrase, storage: storage, server: server).account.email
    }

    /// A new master password without the old one, then the usual sign-in with it.
    /// Every attempt starts from `open`: a nonce is good for one.
    public static func recover(storage: VaultStorage, server: Server, phrase: RecoveryPhrase, newPassword: String) async throws -> Vault {
        guard newPassword.count >= 12 else { throw APIError.refused("err.passwordShort") }
        let (api, opened, keys) = try await opened(phrase, storage: storage, server: server)
        let known = try storage.account().flatMap { $0.id == opened.userID && $0.server == api.server ? $0.kdf : nil }
        let kdf = try recoveryKdf(server: try await api.prelogin(email: opened.email), known: known, salt: Random.bytes(16))
        let body = try finishBody(phrase: phrase, opened: opened, keys: keys, password: newPassword, kdf: kdf, deviceID: api.deviceID)

        func enter() async throws -> Vault {
            guard case .done(let vault) = try await signIn(storage: storage, server: api.server, email: opened.email, password: newPassword)
            else { throw APIError.badTwoFactor }
            return vault
        }
        do {
            _ = try await api.call("POST", ["recovery", "finish"], body)
        } catch where mayBeSaved(error) {
            do { return try await enter() } catch APIError.badPassword { throw error } catch { throw RecoveryFlowError.maybeSaved(error) }
        }
        // They hold the old password, which opens nothing now.
        for name in ["pin", "biometric"] { try? storage.keychain.remove(name) }
        do { return try await enter() } catch { throw RecoveryFlowError.savedNotSignedIn(error) }
    }

    private static func opened(_ phrase: RecoveryPhrase, storage: VaultStorage, server: Server) async throws
        -> (api: KeywardAPI, account: RecoveryOpenResult, keys: AccountKeys) {
        let server = try await server.identified()
        guard server.kind == .keyward else { throw APIError.refused("err.unsupportedByServer") }
        let api = KeywardAPI(server: server, deviceID: try storage.deviceID())
        let opened = try await api.recoveryOpen(auth: phrase.auth)
        // The server finds the account by the phrase alone, and this place may belong to another one.
        if let here = try storage.account(), here.server != server || here.id != opened.userID {
            throw RecoveryFlowError.otherAccount(opened.email)
        }
        return (api, opened, try openRecoveryBlob(phrase: phrase, opened: opened))
    }

    private static func finishBody(phrase: RecoveryPhrase, opened: RecoveryOpenResult, keys: AccountKeys,
                                   password: String, kdf: Kdf, deviceID: String) throws -> JSON {
        guard case .salted(let iterations, let memory, let lanes, let salt) = kdf, let nonce = Data(base64Encoded: opened.nonce)
        else { throw APIError.unreadable }
        let master = try MasterKey.derive(password: password, email: opened.email, kdf: kdf)
        let key = KeywardBackend.unlockKey(master).enc.withBytes { SymmetricKey(data: $0) }
        let authHash = KeywardBackend.authHash(master)

        var pair = keys.box.rawRepresentation + keys.identity.rawRepresentation
        defer { pair.resetBytes(in: 0..<pair.count) }
        let aad = Data(opened.userID.utf8)
        let wrapped = try KeywardCrypto.seal(pair, key: key, aad: aad)
        guard try KeywardCrypto.open(wrapped, key: key, aad: aad) == pair else { throw VaultError.damaged }

        let finish = RecoveryPhrase.Finish(
            nonce: nonce, authHash: Data(base64Encoded: authHash)!, kdfSalt: salt.base64EncodedString(), kdfType: "argon2id",
            memoryKiB: Int(memory), iterations: Int(iterations), parallelism: Int(lanes), protectedPrivateKey: wrapped, deviceID: deviceID)
        return [
            "recovery_auth": .string(phrase.auth),
            "nonce": .string(opened.nonce),
            "signature": .string(try finish.signature(keys, userID: opened.userID)),
            "new_auth_hash": .string(authHash),
            "new_kdf_salt": .string(finish.kdfSalt),
            "kdf": .object(["type": .string(finish.kdfType), "memory": .int(Int64(memory)),
                            "iters": .int(Int64(iterations)), "parallel": .int(Int64(lanes))]),
            "new_protected_private_key": .string(wrapped),
            "device_id": .string(deviceID),
            "device_name": "keyward iOS",
            "platform": "ios",
        ]
    }

    // MARK: Recovery key state

    /// Reads the recovery key state from the last cached sync profile.
    /// Returns nil for non-keyward servers or servers too old to include it.
    public func recoveryKeyState() throws -> RecoveryKeyState? {
        guard account.server.kind == .keyward else { return nil }
        let encKey = try unlocked(key)
        guard let sync = try storage.sync(key: backend.cacheKey(encKey)) else { return nil }
        return RecoveryKeyState.from(sync["profile"]["recovery_key"])
    }
}

/// Never weaker than today's default, than what the server names, or than what this device knew.
func recoveryKdf(server: Kdf, known: Kdf?, salt: Data) throws -> Kdf {
    var (iterations, memory, lanes): (UInt32, UInt32, UInt32) = (3, 65_536, 4)
    for case .salted(let i, let m, let p, _)? in [server, known] {
        (iterations, memory, lanes) = (max(iterations, i), max(memory, m), max(lanes, p))
    }
    return try Kdf.salted(iterations: iterations, memoryKiB: memory, parallelism: lanes, salt: salt).checked()
}

/// No refusal by keyward itself: the answer was lost on the way, or a proxy answered instead.
func mayBeSaved(_ error: any Error) -> Bool {
    switch error {
    case is RecoveryFlowError: false
    case APIError.status(let status): status >= 500
    case APIError.unreachable, APIError.unreadable: true
    case is APIError: false
    default: true
    }
}
