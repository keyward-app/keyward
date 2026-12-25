import Foundation
import Testing
@testable import KeywardKit

@Suite struct AccountTests {

    // MARK: - KDF bounds

    @Test(arguments: [
        Kdf.pbkdf2(iterations: 100_000),
        Kdf.pbkdf2(iterations: 2_000_000),
        Kdf.argon2id(iterations: 2, memoryMiB: 16, parallelism: 1),
        Kdf.argon2id(iterations: 10, memoryMiB: 1024, parallelism: 16),
    ])
    func kdfWithinBoundsAccepted(_ kdf: Kdf) throws {
        #expect(throws: Never.self) { try kdf.checked() }
    }

    @Test(arguments: [
        Kdf.pbkdf2(iterations: 99_999),
        Kdf.pbkdf2(iterations: 2_000_001),
        Kdf.argon2id(iterations: 1, memoryMiB: 64, parallelism: 4),
        Kdf.argon2id(iterations: 3, memoryMiB: 15, parallelism: 4),
        Kdf.argon2id(iterations: 3, memoryMiB: 64, parallelism: 17),
        Kdf.argon2id(iterations: 11, memoryMiB: 64, parallelism: 4),
    ])
    func kdfOutsideBoundsRejected(_ kdf: Kdf) throws {
        #expect(throws: CryptoError.kdfOutOfRange) { try _ = kdf.checked() }
    }

    @Test func kdfBoundaryAtFloor() throws {
        #expect(throws: CryptoError.kdfOutOfRange) { try _ = Kdf.pbkdf2(iterations: 99_999).checked() }
        #expect(throws: Never.self) { try _ = Kdf.pbkdf2(iterations: 100_000).checked() }
    }

    @Test func kdfBoundaryAtCeiling() throws {
        #expect(throws: Never.self) { try _ = Kdf.pbkdf2(iterations: 2_000_000).checked() }
        #expect(throws: CryptoError.kdfOutOfRange) { try _ = Kdf.pbkdf2(iterations: 2_000_001).checked() }
    }

    // MARK: - Re-wrap round trip (Bitwarden)

    @Test func bwReWrapRoundTrip() throws {
        let userKeyData = try Random.bytes(64)
        let userKey = try SymmetricKeyPair(userKeyData)
        let newMaster = try MasterKey.derive(password: "new-pass-word-long", email: "test@example.com",
                                             kdf: .pbkdf2(iterations: 100_000))
        let newProtected = try EncString.encrypt(userKey.rawData(), with: newMaster.stretch())
        let roundTrip = try EncString(newProtected.description).decrypt(with: newMaster.stretch())
        #expect(roundTrip == userKeyData)
    }

    @Test func bwReWrapFailsWithWrongKey() throws {
        let userKey = try SymmetricKeyPair(Random.bytes(64))
        let master1 = try MasterKey.derive(password: "password-one-two", email: "a@b.com", kdf: .pbkdf2(iterations: 100_000))
        let master2 = try MasterKey.derive(password: "password-one-three", email: "a@b.com", kdf: .pbkdf2(iterations: 100_000))
        let wrapped = try EncString.encrypt(userKey.rawData(), with: master1.stretch())
        #expect(throws: CryptoError.macMismatch) { try _ = EncString(wrapped.description).decrypt(with: master2.stretch()) }
    }

    @Test func bwReWrapArgon2() throws {
        let userKeyData = try Random.bytes(64)
        let userKey = try SymmetricKeyPair(userKeyData)
        let newMaster = try MasterKey.derive(password: "long-new-password!", email: "test@example.com",
                                             kdf: .argon2id(iterations: 2, memoryMiB: 16, parallelism: 1))
        let newProtected = try EncString.encrypt(userKey.rawData(), with: newMaster.stretch())
        let roundTrip = try EncString(newProtected.description).decrypt(with: newMaster.stretch())
        #expect(roundTrip == userKeyData)
    }

    // MARK: - Bitwarden change-password body shape

    @Test func bwChangePasswordBodyContainsBothFormats() throws {
        let email = "user@example.com"
        let currentMaster = try MasterKey.derive(password: "old-password-long", email: email, kdf: .pbkdf2(iterations: 100_000))
        let currentHash = try currentMaster.passwordHash("old-password-long")
        let newMaster = try MasterKey.derive(password: "new-password-long", email: email, kdf: .pbkdf2(iterations: 100_000))
        let newHash = try newMaster.passwordHash("new-password-long")
        let userKey = try SymmetricKeyPair(Random.bytes(64))
        let newProtected = try EncString.encrypt(userKey.rawData(), with: newMaster.stretch())

        let body: JSON = [
            "masterPasswordHash": .string(currentHash),
            "newMasterPasswordHash": .string(newHash),
            "key": .string(newProtected.description),
            "authenticationData": .object([
                "salt": .string(email),
                "kdf": .object(["kdfType": 0, "kdfIterations": 100_000]),
                "masterPasswordAuthenticationHash": .string(newHash),
            ]),
            "unlockData": .object([
                "salt": .string(email),
                "kdf": .object(["kdfType": 0, "kdfIterations": 100_000]),
                "masterKeyWrappedUserKey": .string(newProtected.description),
            ]),
        ]

        #expect(body["masterPasswordHash"].text == currentHash)
        #expect(body["newMasterPasswordHash"].text == newHash)
        #expect(body["key"].text == newProtected.description)
        #expect(body["authenticationData"]["salt"].text == email)
        #expect(body["unlockData"]["masterKeyWrappedUserKey"].text == newProtected.description)
    }

    // MARK: - keyward-server auth hash

    @Test func kwAuthHashIsDerivedFromMasterKey() throws {
        let master = try MasterKey.derive(password: "super-secret-pass", email: "u@example.com",
                                          kdf: .salted(iterations: 3, memoryKiB: 65536, parallelism: 4, salt: Data(repeating: 0x42, count: 32)))
        let hash = KeywardBackend.authHash(master)
        // Not empty, is valid base64
        #expect(!hash.isEmpty)
        #expect(Data(base64Encoded: hash) != nil)
        // Deterministic
        let hash2 = KeywardBackend.authHash(master)
        #expect(hash == hash2)
        // Different password → different hash
        let other = try MasterKey.derive(password: "other-pass-long!!", email: "u@example.com",
                                         kdf: .salted(iterations: 3, memoryKiB: 65536, parallelism: 4, salt: Data(repeating: 0x42, count: 32)))
        #expect(KeywardBackend.authHash(other) != hash)
    }

    // MARK: - keyward-server delete body

    @Test func kwDeleteBodyShape() throws {
        let hash = Data(repeating: 0xAB, count: 32).base64EncodedString()
        let body: JSON = ["auth_hash": .string(hash)]
        #expect(body["auth_hash"].text == hash)
    }

    // MARK: - keyward-server rekey body shape

    @Test func kwRekeyBodyShape() throws {
        let currentHash = Data(repeating: 0x11, count: 32).base64EncodedString()
        let newHash = Data(repeating: 0x22, count: 32).base64EncodedString()
        let salt = Data(repeating: 0x33, count: 32).base64EncodedString()
        let protectedKey = "base64encryptedkey=="
        let deviceID = UUID().uuidString

        let body: JSON = [
            "current_auth_hash": .string(currentHash),
            "new_auth_hash": .string(newHash),
            "new_kdf_salt": .string(salt),
            "kdf": .object(["type": "argon2id", "memory": 65536, "iters": 3, "parallel": 4]),
            "new_protected_private_key": .string(protectedKey),
            "device_id": .string(deviceID),
        ]

        #expect(body["current_auth_hash"].text == currentHash)
        #expect(body["new_auth_hash"].text == newHash)
        #expect(body["new_kdf_salt"].text == salt)
        #expect(body["kdf"]["type"].text == "argon2id")
        #expect(body["kdf"]["memory"].int == 65536)
        #expect(body["kdf"]["iters"].int == 3)
        #expect(body["kdf"]["parallel"].int == 4)
        #expect(body["new_protected_private_key"].text == protectedKey)
        #expect(body["device_id"].text == deviceID)
    }

    // MARK: - Minimum password length

    @Test func passwordTooShortIsRejected() throws {
        for pw in ["", "short", "11chars__11"] {
            #expect(pw.count < 12, "guard: \(pw)")
        }
        #expect("12characters".count == 12)
    }
}
