import CryptoKit
import Foundation
import LocalAuthentication
import os
import Security

/// Items never leave this device and are readable only while it is unlocked.
public struct Keychain: Sendable {
    let service: String
    let accessGroup: String?
    private var memory: Memory?

    public init(service: String, accessGroup: String?) {
        self.service = service
        self.accessGroup = accessGroup
    }

    /// Gone with the process: for a vault that must leave no trace, such as the one of the demo.
    public static func inMemory() -> Keychain {
        var keychain = Keychain(service: "", accessGroup: nil)
        keychain.memory = Memory()
        return keychain
    }

    #if os(macOS)
    /// Whether this Mac has a chip that keeps the key for Touch ID (`BiometricLock`).
    public static var hasChip: Bool { BiometricLock.isAvailable }
    #endif

    private final class Memory: Sendable {
        let items = OSAllocatedUnfairLock<[String: Data]>(initialState: [:])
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
    /// `chipless`: on a Mac without its chip, see `BiometricLock`.
    public func set(_ data: Data, for name: String, biometric: Bool = false, chipless: Bool = false) throws {
        if let memory { return memory.items.withLock { $0[name] = data } }
        try remove(name)
        var q = query(name)
        #if os(macOS)
        q[kSecValueData] = biometric ? try JSONEncoder().encode(BiometricLock(data, chipless: chipless)) : data
        #else
        q[kSecValueData] = data
        if biometric {
            guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .biometryCurrentSet, nil) else {
                throw VaultError.keychain(errSecParam)
            }
            q[kSecAttrAccessControl] = access
        } else {
            q[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        }
        #endif
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw VaultError.keychain(status) }
    }

    public func get(_ name: String, context: LAContext? = nil) throws -> Data? {
        if let memory { return memory.items.withLock { $0[name] } }
        var q = query(name)
        q[kSecReturnData] = true
        #if !os(macOS)
        if let context { q[kSecUseAuthenticationContext] = context }
        #endif
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = out as? Data else { throw VaultError.keychain(status) }
        #if os(macOS)
        if let context {
            let lock = try JSONDecoder().decode(BiometricLock.self, from: data)
            // As on the phone, where the system itself forgets the key together with the old fingers.
            if lock.isStale(context) { try remove(name); return nil }
            return try lock.open(context)
        }
        #endif
        return data
    }

    public func remove(_ name: String) throws {
        if let memory { return memory.items.withLock { $0[name] = nil } }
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

    init(pin: String, key: SymmetricKeyPair, make: () throws -> SecureEnclave.P256.KeyAgreement.PrivateKey = { try .init() }) throws {
        salt = try Random.bytes(16).base64URL
        left = Self.tries
        if SecureEnclave.isAvailable {
            guard let made = try? make() else { throw VaultError.chipRefused }
            chip = made.dataRepresentation
        }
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
