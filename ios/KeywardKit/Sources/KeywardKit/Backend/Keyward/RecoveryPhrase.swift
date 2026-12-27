import CryptoKit
import Foundation

/// Callers that import KeywardKit need public visibility.
public enum RecoveryError: Error, Equatable {
    case wordCount(Int)
    /// Positions as printed on the paper, from 1.
    case unknownWords([Int])
    /// Every word is in the list, but one of them is not the right one or two are swapped.
    case checksum
    /// The blob opened, yet holds keys of a different account than this one.
    case keysDiffer
}

/// The account's private keys: they open every vault and sign for the account.
struct AccountKeys: Sendable {
    struct Public: Equatable, Sendable {
        let box: Data
        let identity: Data
    }

    let box: Curve25519.KeyAgreement.PrivateKey
    let identity: Curve25519.Signing.PrivateKey

    var publicKeys: Public { Public(box: box.publicKey.rawRepresentation, identity: identity.publicKey.rawRepresentation) }
}

/// 256 random bits written as 24 words. Alone it opens the account; bytes are pinned by `recovery.json`.
public struct RecoveryPhrase: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public static let wordCount = 24
    public static var wordList: [String] { RecoveryWords.all }

    let entropy: SecretBytes

    public var description: String { "RecoveryPhrase" }
    public var debugDescription: String { description }

    public static func random() throws -> RecoveryPhrase { RecoveryPhrase(entropy: SecretBytes(try Random.bytes(32))) }

    private init(entropy: SecretBytes) { self.entropy = entropy }

    public init(_ typed: String) throws {
        let words = typed.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard words.count == Self.wordCount else { throw RecoveryError.wordCount(words.count) }
        let indexes = words.map { RecoveryWords.index[$0] }
        let unknown = indexes.enumerated().filter { $0.element == nil }.map { $0.offset + 1 }
        guard unknown.isEmpty else { throw RecoveryError.unknownWords(unknown) }

        var bytes = Data(count: 33)
        for (word, index) in indexes.enumerated() {
            for bit in 0..<11 where index! >> (10 - bit) & 1 == 1 {
                let at = word * 11 + bit
                bytes[at / 8] |= 0x80 >> (at % 8)
            }
        }
        defer { bytes.resetBytes(in: 0..<33) }
        guard SHA256.hash(data: bytes.prefix(32)).first(where: { _ in true }) == bytes[32] else { throw RecoveryError.checksum }
        entropy = SecretBytes(bytes.prefix(32))
    }

    public var words: [String] {
        entropy.withBytes { entropy in
            let checksum = SHA256.hash(data: entropy).first { _ in true }!
            return (0..<Self.wordCount).map { word in
                let index = (0..<11).reduce(0) { value, bit in
                    let at = word * 11 + bit
                    let byte = at < 256 ? entropy[at / 8] : checksum
                    return value << 1 | Int(byte >> (7 - at % 8) & 1)
                }
                return RecoveryWords.all[index]
            }
        }
    }

    var enc: SecretBytes { KeywardCrypto.hkdf(entropy, "keyward:recovery:enc") }

    /// What the server knows the phrase by; it opens nothing.
    var auth: String { authBytes.withBytes { Data($0).base64EncodedString() } }

    var authHashHex: String { authBytes.withBytes { SHA256.hash(data: $0) }.map { String(format: "%02x", $0) }.joined() }

    private var authBytes: SecretBytes { KeywardCrypto.hkdf(entropy, "keyward:recovery:auth") }

    /// Tells one paper from another.
    public var mark: String { String(authHashHex.prefix(4)).uppercased() }

    var boxKey: Curve25519.KeyAgreement.PrivateKey {
        get throws { try KeywardCrypto.hkdf(entropy, "keyward:recovery:box").withBytes { try .init(rawRepresentation: $0) } }
    }

    func seal(_ keys: AccountKeys, userID: String) throws -> String {
        var pair = keys.box.rawRepresentation + keys.identity.rawRepresentation
        defer { pair.resetBytes(in: 0..<pair.count) }
        return try KeywardCrypto.seal(pair, key: enc.withBytes { SymmetricKey(data: $0) }, aad: Self.context("keyward:recovery:v1:", userID))
    }

    func open(_ blob: String, userID: String, expecting known: AccountKeys.Public) throws -> AccountKeys {
        guard Data(base64Encoded: blob)?.count == 1 + 12 + 64 + 16 else { throw CryptoError.malformed }
        var pair = try KeywardCrypto.open(blob, key: enc.withBytes { SymmetricKey(data: $0) }, aad: Self.context("keyward:recovery:v1:", userID))
        defer { pair.resetBytes(in: 0..<pair.count) }
        let keys = try AccountKeys(box: .init(rawRepresentation: pair.prefix(32)), identity: .init(rawRepresentation: pair.suffix(32)))
        guard keys.publicKeys == known else { throw RecoveryError.keysDiffer }
        return keys
    }

    func publicKeyMessage(userID: String) throws -> Data {
        try Self.context("keyward:recovery:pub:v1", userID) + boxKey.publicKey.rawRepresentation
    }

    func signedPublicKey(_ keys: AccountKeys, userID: String) throws -> (key: String, signature: String) {
        try (boxKey.publicKey.rawRepresentation.base64EncodedString(),
             keys.identity.signature(for: publicKeyMessage(userID: userID)).base64EncodedString())
    }

    private static func context(_ label: String, _ userID: String) -> Data { Data((label + userID.lowercased()).utf8) }

    /// The new password of a recovered account. The signature proves that the blob was opened.
    struct Finish: Sendable {
        let nonce: Data
        let authHash: Data
        let kdfSalt: String
        let kdfType: String
        let memoryKiB: Int
        let iterations: Int
        let parallelism: Int
        let protectedPrivateKey: String
        let deviceID: String

        var fieldsHash: SHA256.Digest {
            let fields = [authHash, Data(kdfSalt.utf8), Data(kdfType.utf8), Self.u32(memoryKiB), Self.u32(iterations), Self.u32(parallelism),
                          Data(protectedPrivateKey.utf8), Data(deviceID.utf8)]
            return SHA256.hash(data: fields.reduce(into: Data()) { $0 += Self.u32($1.count) + $1 })
        }

        func message(userID: String) -> Data { RecoveryPhrase.context("keyward:recovery:finish:v1", userID) + nonce + Data(fieldsHash) }

        func signature(_ keys: AccountKeys, userID: String) throws -> String {
            try keys.identity.signature(for: message(userID: userID)).base64EncodedString()
        }

        private static func u32(_ value: Int) -> Data { withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) } }
    }
}
