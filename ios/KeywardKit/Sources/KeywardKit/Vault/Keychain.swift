import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// Items never leave this device and are readable only while it is unlocked.
public struct Keychain: Sendable {
    let service: String
    let accessGroup: String?

    public init(service: String, accessGroup: String?) {
        self.service = service
        self.accessGroup = accessGroup
    }

    private func query(_ name: String) -> [CFString: Any] {
        var q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: name]
        #if os(iOS)
        q[kSecUseDataProtectionKeychain] = true
        #endif
        if let accessGroup { q[kSecAttrAccessGroup] = accessGroup }
        return q
    }

    /// `biometric`: the system opens it only after Face ID or Touch ID, and forgets
    /// it when the enrolled faces or fingers change.
    public func set(_ data: Data, for name: String, biometric: Bool = false) throws {
        try remove(name)
        var q = query(name)
        q[kSecValueData] = data
        if biometric {
            guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .biometryCurrentSet, nil) else {
                throw VaultError.keychain(errSecParam)
            }
            q[kSecAttrAccessControl] = access
        } else {
            q[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        }
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw VaultError.keychain(status) }
    }

    public func get(_ name: String, context: LAContext? = nil) throws -> Data? {
        var q = query(name)
        q[kSecReturnData] = true
        if let context { q[kSecUseAuthenticationContext] = context }
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = out as? Data else { throw VaultError.keychain(status) }
        return data
    }

    public func remove(_ name: String) throws {
        let status = SecItemDelete(query(name) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw VaultError.keychain(status) }
    }
}

/// The user key sealed under a PIN. Five wrong tries erase it: a short PIN is
/// only as strong as the number of guesses.
struct PINLock: Codable, Sendable {
    static let tries = 5
    static let kdf = Kdf.argon2id(iterations: 3, memoryMiB: 64, parallelism: 1)

    var salt: String
    var sealed: String
    var left: Int
    /// A key that never leaves this phone's Secure Enclave. Every guess has to pass through it,
    /// so a copy of this lock cannot be guessed at elsewhere. Nil where there is no such chip.
    var chip: Data?

    init(pin: String, key: SymmetricKeyPair) throws {
        salt = try Random.bytes(16).base64URL
        left = Self.tries
        chip = SecureEnclave.isAvailable ? try SecureEnclave.P256.KeyAgreement.PrivateKey().dataRepresentation : nil
        sealed = ""
        sealed = try EncString.encrypt(key.rawData(), with: lock(pin)).description
    }

    /// Made before the chip took part.
    var isOld: Bool { chip == nil && SecureEnclave.isAvailable }

    func open(pin: String) throws -> SymmetricKeyPair {
        try SymmetricKeyPair(EncString(sealed).decrypt(with: lock(pin)))
    }

    private func lock(_ pin: String) throws -> SymmetricKeyPair {
        let typed = try MasterKey.derive(password: pin, email: salt, kdf: Self.kdf)
        guard let chip else { return typed.stretch() }
        let point = try P256.KeyAgreement.PrivateKey(rawRepresentation: typed.bytes.withBytes { Data($0) }).publicKey
        let secret = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: chip).sharedSecretFromKeyAgreement(with: point)
        let both = secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(salt.utf8), sharedInfo: Data("keyward:pin".utf8), outputByteCount: 64)
        return try SymmetricKeyPair(both.withUnsafeBytes { Data($0) })
    }
}
