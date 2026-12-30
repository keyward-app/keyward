import CArgon2
import CommonCrypto
import CryptoKit
import Foundation
import Security

public enum CryptoError: Error, Equatable {
    case badKeyLength(Int)
    case malformed
    case unsupportedType(String)
    case macMismatch
    case decryptFailed
    case kdfOutOfRange
    case kdfFailed(Int32)
    case rsa
    case random
}

/// Key bytes that are wiped when the last reference goes away.
public final class SecretBytes: @unchecked Sendable {
    private let pointer: UnsafeMutableRawBufferPointer

    public var count: Int { pointer.count }

    public init(_ data: Data) {
        pointer = .allocate(byteCount: data.count, alignment: 16)
        data.copyBytes(to: pointer)
    }

    init(count: Int, fill: (UnsafeMutableRawBufferPointer) throws -> Void) rethrows {
        pointer = .allocate(byteCount: count, alignment: 16)
        pointer.initializeMemory(as: UInt8.self, repeating: 0)
        try fill(pointer)
    }

    deinit {
        if let base = pointer.baseAddress { memset_s(base, pointer.count, 0, pointer.count) }
        pointer.deallocate()
    }

    public func withBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R {
        try body(UnsafeRawBufferPointer(pointer))
    }
}

public enum Random {
    public static func bytes(_ count: Int) throws -> Data {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }
        guard status == errSecSuccess else { throw CryptoError.random }
        return data
    }
}

/// The bounds match `crates/bw/src/crypto.rs`: a server must not be able to
/// make the password hash cheap to brute-force, nor hang the phone.
public enum Kdf: Codable, Equatable, Sendable {
    case pbkdf2(iterations: UInt32)
    case argon2id(iterations: UInt32, memoryMiB: UInt32, parallelism: UInt32)
    /// keyward-server: a random salt instead of the email, memory in KiB.
    case salted(iterations: UInt32, memoryKiB: UInt32, parallelism: UInt32, salt: Data)

    public func checked() throws -> Kdf {
        let ok = switch self {
        case .pbkdf2(let iterations):
            (100_000...2_000_000).contains(iterations)
        case .argon2id(let iterations, let memory, let parallelism):
            (2...10).contains(iterations) && (16...1024).contains(memory) && (1...16).contains(parallelism)
        case .salted(let iterations, let memory, let parallelism, let salt):
            (3...10).contains(iterations) && (65_536...1_048_576).contains(memory) && (1...16).contains(parallelism) && salt.count >= 16
        }
        guard ok else { throw CryptoError.kdfOutOfRange }
        return self
    }

    /// A server that asks for less work than last time wants a hash that is cheaper to guess from.
    func checked(against known: Kdf?) throws -> Kdf {
        let weaker = switch (known, self) {
        case (.pbkdf2(let before), .pbkdf2(let now)): now < before
        case (.argon2id(let before, let memoryBefore, _), .argon2id(let now, let memory, _)),
             (.salted(let before, let memoryBefore, _, _), .salted(let now, let memory, _, _)): now < before || memory < memoryBefore
        case (.argon2id, .pbkdf2): true
        default: false
        }
        if weaker { throw CryptoError.kdfOutOfRange }
        return self
    }
}

public struct SymmetricKeyPair: Sendable {
    let enc: SecretBytes
    let mac: SecretBytes

    public init(_ raw: Data) throws {
        guard raw.count == 64 else { throw CryptoError.badKeyLength(raw.count) }
        enc = SecretBytes(raw.prefix(32))
        mac = SecretBytes(raw.suffix(32))
    }

    init(enc: SecretBytes, mac: SecretBytes) {
        self.enc = enc
        self.mac = mac
    }

    public static func generate() throws -> SymmetricKeyPair { try SymmetricKeyPair(Random.bytes(64)) }

    public func rawData() -> Data {
        enc.withBytes { Data($0) } + mac.withBytes { Data($0) }
    }

    fileprivate func sign(_ iv: Data, _ ct: Data) -> HMAC<SHA256> {
        var hmac = HMAC<SHA256>(key: mac.withBytes { SymmetricKey(data: $0) })
        hmac.update(data: iv)
        hmac.update(data: ct)
        return hmac
    }
}

public struct MasterKey: Sendable {
    let bytes: SecretBytes

    public static func derive(password: String, email: String, kdf: Kdf) throws -> MasterKey {
        try derive(password: password, salt: Data(email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().utf8), kdf: kdf)
    }

    static func derive(password: String, salt: Data, kdf: Kdf) throws -> MasterKey {
        let password = SecretBytes(Data(password.utf8))
        switch try kdf.checked() {
        case .pbkdf2(let iterations):
            return MasterKey(bytes: try pbkdf2(password, salt: salt, iterations: iterations))
        case .argon2id(let iterations, let memory, let parallelism):
            return MasterKey(bytes: try argon2id(password, salt: Data(SHA256.hash(data: salt)), iterations: iterations,
                                                 memoryKiB: memory * 1024, parallelism: parallelism))
        case .salted(let iterations, let memory, let parallelism, let salt):
            return MasterKey(bytes: try argon2id(password, salt: salt, iterations: iterations, memoryKiB: memory, parallelism: parallelism))
        }
    }

    private static func argon2id(_ password: SecretBytes, salt: Data, iterations: UInt32, memoryKiB: UInt32, parallelism: UInt32) throws -> SecretBytes {
        try SecretBytes(count: 32) { out in
            let status = password.withBytes { pw in
                salt.withUnsafeBytes { salt in
                    argon2id_hash_raw(iterations, memoryKiB, parallelism, pw.baseAddress, pw.count,
                                      salt.baseAddress, salt.count, out.baseAddress, out.count)
                }
            }
            guard status == 0 else { throw CryptoError.kdfFailed(status) }
        }
    }

    /// What the server receives at login; the master key cannot be derived from it.
    public func passwordHash(_ password: String) throws -> String {
        try Self.pbkdf2(bytes, salt: Data(password.utf8), iterations: 1).withBytes { Data($0).base64EncodedString() }
    }

    public func stretch() -> SymmetricKeyPair {
        let prk = bytes.withBytes { SymmetricKey(data: $0) }
        func expand(_ info: String) -> SecretBytes {
            HKDF<SHA256>.expand(pseudoRandomKey: prk, info: Data(info.utf8), outputByteCount: 32)
                .withUnsafeBytes { SecretBytes(Data($0)) }
        }
        return SymmetricKeyPair(enc: expand("enc"), mac: expand("mac"))
    }

    private static func pbkdf2(_ password: SecretBytes, salt: Data, iterations: UInt32) throws -> SecretBytes {
        try SecretBytes(count: 32) { out in
            let status = password.withBytes { pw in
                salt.withUnsafeBytes { salt in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2), pw.bindMemory(to: CChar.self).baseAddress, pw.count,
                        salt.bindMemory(to: UInt8.self).baseAddress, salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), iterations,
                        out.bindMemory(to: UInt8.self).baseAddress, out.count)
                }
            }
            guard status == kCCSuccess else { throw CryptoError.kdfFailed(status) }
        }
    }
}

public enum EncString: Equatable, Sendable, CustomStringConvertible {
    /// `2.iv|ct|mac`: AES-256-CBC, HMAC-SHA256.
    case symmetric(iv: Data, ct: Data, mac: Data)
    /// `3.ct` is RSA-OAEP with SHA-256, `4.ct` with SHA-1.
    case asymmetric(ct: Data, sha256: Bool)

    public init(_ text: String) throws {
        guard let dot = text.firstIndex(of: ".") else { throw CryptoError.malformed }
        let type = String(text[..<dot])
        let parts = try text[text.index(after: dot)...].split(separator: "|", omittingEmptySubsequences: false).map {
            guard let data = Data(base64Encoded: String($0)) else { throw CryptoError.malformed }
            return data
        }
        switch type {
        case "2":
            guard parts.count == 3 else { throw CryptoError.malformed }
            self = .symmetric(iv: parts[0], ct: parts[1], mac: parts[2])
        case "3", "4":
            guard parts.count == 1 else { throw CryptoError.malformed }
            self = .asymmetric(ct: parts[0], sha256: type == "3")
        default:
            throw CryptoError.unsupportedType(type)
        }
    }

    public var description: String {
        switch self {
        case .symmetric(let iv, let ct, let mac):
            "2.\(iv.base64EncodedString())|\(ct.base64EncodedString())|\(mac.base64EncodedString())"
        case .asymmetric(let ct, let sha256):
            "\(sha256 ? 3 : 4).\(ct.base64EncodedString())"
        }
    }

    public static func encrypt(_ plain: Data, with key: SymmetricKeyPair) throws -> EncString {
        let iv = try Random.bytes(kCCBlockSizeAES128)
        let ct = try aes(CCOperation(kCCEncrypt), plain, iv: iv, key: key.enc)
        return .symmetric(iv: iv, ct: ct, mac: Data(key.sign(iv, ct).finalize()))
    }

    /// The mac is checked before anything is decrypted, in constant time.
    public func decrypt(with key: SymmetricKeyPair) throws -> Data {
        guard case .symmetric(let iv, let ct, let mac) = self else { throw CryptoError.malformed }
        guard iv.count == kCCBlockSizeAES128 else { throw CryptoError.malformed }
        let expected = key.sign(iv, ct).finalize()
        guard expected == mac else { throw CryptoError.macMismatch }
        return try Self.aes(CCOperation(kCCDecrypt), ct, iv: iv, key: key.enc)
    }

    /// For the owner of `key`.
    static func encrypt(_ plain: Data, to key: RSAPrivateKey) throws -> EncString { .asymmetric(ct: try key.encrypt(plain), sha256: false) }

    static func encrypt(_ plain: Data, to key: RSAPublicKey) throws -> EncString { .asymmetric(ct: try key.encrypt(plain), sha256: false) }

    public func decrypt(with key: RSAPrivateKey) throws -> Data {
        guard case .asymmetric(let ct, let sha256) = self else { throw CryptoError.malformed }
        return try key.decrypt(ct, sha256: sha256)
    }

    private static func aes(_ operation: CCOperation, _ input: Data, iv: Data, key: SecretBytes) throws -> Data {
        var out = Data(count: input.count + kCCBlockSizeAES128)
        let capacity = out.count
        var moved = 0
        let status = out.withUnsafeMutableBytes { out in
            input.withUnsafeBytes { input in
                iv.withUnsafeBytes { iv in
                    key.withBytes { key in
                        CCCrypt(operation, CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                                key.baseAddress, key.count, iv.baseAddress,
                                input.baseAddress, input.count, out.baseAddress, capacity, &moved)
                    }
                }
            }
        }
        guard status == kCCSuccess else { throw CryptoError.decryptFailed }
        return out.prefix(moved)
    }
}

public struct RSAPrivateKey: @unchecked Sendable {
    private let key: SecKey

    /// The vault holds PKCS#8; Security takes PKCS#1, the octet string inside it.
    public init(pkcs8 der: Data) throws {
        var outer = DERReader(der)
        var body = DERReader(try outer.read(0x30))
        _ = try body.read(0x02)
        _ = try body.read(0x30)
        try self.init(pkcs1: body.read(0x04))
    }

    init(pkcs1 der: Data) throws {
        let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPrivate] as CFDictionary
        guard let key = SecKeyCreateWithData(der as CFData, attributes, nil) else { throw CryptoError.rsa }
        self.key = key
    }

    /// From the numbers of an OpenSSH file, which leaves out the two that Security wants beside them.
    init(n: Data, e: Data, d: Data, p: Data, q: Data, inverse: Data) throws {
        guard n.count <= 2049, [e, d, p, q, inverse].allSatisfy({ !$0.isEmpty && $0.count <= n.count }) else { throw CryptoError.rsa }
        let numbers = try [Data([0]), n, e, d, p, q, Self.remainder(d, by: p), Self.remainder(d, by: q), inverse]
        try self.init(pkcs1: Self.der(0x30, numbers.reduce(Data()) { $0 + Self.der(0x02, $1) }))
    }

    /// `number` mod `prime` − 1, bit by bit.
    private static func remainder(_ number: Data, by prime: Data) throws -> Data {
        var limit = [UInt8](prime.drop { $0 == 0 })
        guard let last = limit.last, last & 1 == 1, limit.count > 1 else { throw CryptoError.rsa }
        limit[limit.count - 1] = last - 1
        limit.insert(0, at: 0)
        var rest = [UInt8](repeating: 0, count: limit.count)
        for byte in number {
            for shift in (0..<8).reversed() {
                var carry = byte >> UInt8(shift) & 1
                for at in rest.indices.reversed() { (rest[at], carry) = (rest[at] << 1 | carry, rest[at] >> 7) }
                guard !rest.lexicographicallyPrecedes(limit) else { continue }
                var borrow = 0
                for at in rest.indices.reversed() {
                    let left = Int(rest[at]) - Int(limit[at]) - borrow
                    borrow = left < 0 ? 1 : 0
                    rest[at] = UInt8(truncatingIfNeeded: left)
                }
            }
        }
        // As DER writes a number: no idle zeros, and one where the first bit would make it negative.
        let short = Data(rest.drop { $0 == 0 })
        return short.first.map { $0 & 0x80 == 0 } == true ? short : Data([0]) + short
    }

    /// Whether a PKCS#8 file says it holds an RSA key, and not one of a curve.
    static func isRSA(pkcs8 der: Data) -> Bool {
        var outer = DERReader(der)
        guard let inside = try? outer.read(0x30) else { return false }
        var body = DERReader(inside)
        guard (try? body.read(0x02)) != nil, let name = try? body.read(0x30) else { return false }
        return Self.algorithm.dropFirst(2).starts(with: name)
    }

    private init(_ key: SecKey) { self.key = key }

    /// In memory only: nothing here asks a keychain to keep it.
    static func generate(bits: Int = 2048) throws -> RSAPrivateKey {
        let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: bits] as CFDictionary
        guard let key = SecKeyCreateRandomKey(attributes, nil) else { throw CryptoError.rsa }
        return RSAPrivateKey(key)
    }

    /// `rsaEncryption` with no parameters.
    private static let algorithm = Data([0x30, 0x0d, 0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01, 0x05, 0x00])

    /// The length is copied inside: outside, its bytes are gone, and an optimised build then wrote others in their place.
    static func der(_ tag: UInt8, _ body: Data) -> Data {
        var length = Data(withUnsafeBytes(of: UInt32(body.count).bigEndian) { Data($0.drop { $0 == 0 }) })
        if body.count > 0x7f { length.insert(0x80 | UInt8(length.count), at: 0) } else { length = Data([UInt8(body.count)]) }
        return Data([tag]) + length + body
    }

    private static func pkcs1(_ key: SecKey) throws -> Data {
        guard let data = SecKeyCopyExternalRepresentation(key, nil) else { throw CryptoError.rsa }
        return data as Data
    }

    func pkcs1() throws -> Data { try Self.pkcs1(key) }

    func pkcs8() throws -> Data { try Self.der(0x30, Data([0x02, 0x01, 0x00]) + Self.algorithm + Self.der(0x04, Self.pkcs1(key))) }

    /// SubjectPublicKeyInfo.
    func publicKey() throws -> Data {
        guard let open = SecKeyCopyPublicKey(key) else { throw CryptoError.rsa }
        return try Self.der(0x30, Self.algorithm + Self.der(0x03, Data([0]) + Self.pkcs1(open)))
    }

    func encrypt(_ plain: Data) throws -> Data {
        guard let open = SecKeyCopyPublicKey(key), let ct = SecKeyCreateEncryptedData(open, .rsaEncryptionOAEPSHA1, plain as CFData, nil) else { throw CryptoError.rsa }
        return ct as Data
    }

    func decrypt(_ ct: Data, sha256: Bool) throws -> Data {
        let algorithm: SecKeyAlgorithm = sha256 ? .rsaEncryptionOAEPSHA256 : .rsaEncryptionOAEPSHA1
        guard let plain = SecKeyCreateDecryptedData(key, algorithm, ct as CFData, nil) else { throw CryptoError.rsa }
        return plain as Data
    }
}

/// Someone else's, as servers hand it out: SubjectPublicKeyInfo.
struct RSAPublicKey: @unchecked Sendable {
    private let key: SecKey

    init(spki der: Data) throws {
        var outer = DERReader(der)
        var body = DERReader(try outer.read(0x30))
        _ = try body.read(0x30)
        let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary
        guard let key = SecKeyCreateWithData(try body.read(0x03).dropFirst() as CFData, attributes, nil) else { throw CryptoError.rsa }
        self.key = key
    }

    func encrypt(_ plain: Data) throws -> Data {
        guard let ct = SecKeyCreateEncryptedData(key, .rsaEncryptionOAEPSHA1, plain as CFData, nil) else { throw CryptoError.rsa }
        return ct as Data
    }
}

struct DERReader {
    private var rest: Data

    init(_ data: Data) { rest = data }

    mutating func read(_ tag: UInt8) throws -> Data {
        guard rest.popFirst() == tag, let first = rest.popFirst() else { throw CryptoError.malformed }
        var length = Int(first)
        if first & 0x80 != 0 {
            let size = Int(first & 0x7f)
            guard (1...4).contains(size), rest.count >= size else { throw CryptoError.malformed }
            length = rest.prefix(size).reduce(0) { $0 << 8 | Int($1) }
            rest = rest.dropFirst(size)
        }
        guard rest.count >= length else { throw CryptoError.malformed }
        defer { rest = rest.dropFirst(length) }
        return Data(rest.prefix(length))
    }
}
