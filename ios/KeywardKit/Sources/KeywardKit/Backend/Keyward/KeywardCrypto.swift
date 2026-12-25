import CSealedBox
import CryptoKit
import Foundation

/// The formats of keyward-server's `docs/SPEC.md`, section 3.1.
enum KeywardCrypto {
    private static let version: UInt8 = 1

    static func hkdf(_ key: SecretBytes, _ info: String) -> SecretBytes {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: key.withBytes { SymmetricKey(data: $0) }, info: Data(info.utf8), outputByteCount: 32)
            .withUnsafeBytes { SecretBytes(Data($0)) }
    }

    /// `version || nonce || ciphertext || tag`, AES-256-GCM.
    static func seal(_ plain: Data, key: SymmetricKey, aad: Data = Data()) throws -> String {
        let box = try AES.GCM.seal(plain, using: key, authenticating: aad)
        return (Data([version]) + box.combined!).base64EncodedString()
    }

    static func open(_ blob: String, key: SymmetricKey, aad: Data = Data()) throws -> Data {
        guard let data = Data(base64Encoded: blob), data.first == version, let box = try? AES.GCM.SealedBox(combined: data.dropFirst()) else {
            throw CryptoError.malformed
        }
        do { return try AES.GCM.open(box, using: key, authenticating: aad) } catch { throw CryptoError.macMismatch }
    }

    /// `version || crypto_box_seal(key)`.
    static func openSealed(_ blob: String, privateKey: Curve25519.KeyAgreement.PrivateKey) throws -> SymmetricKey {
        guard let data = Data(base64Encoded: blob), data.first == version, data.count == 1 + 48 + 32 else { throw CryptoError.malformed }
        let sealed = [UInt8](data.dropFirst())
        let key = try SecretBytes(count: 32) { out in
            let status = privateKey.rawRepresentation.withUnsafeBytes { secret in
                sealed_box_open(out.bindMemory(to: UInt8.self).baseAddress, sealed, sealed.count,
                                [UInt8](privateKey.publicKey.rawRepresentation), secret.bindMemory(to: UInt8.self).baseAddress)
            }
            guard status == 0 else { throw CryptoError.macMismatch }
        }
        return key.withBytes { SymmetricKey(data: $0) }
    }

    /// Ties an item's contents to its place, so the server cannot swap or retype them.
    static func itemContext(vault: String, item: String, type: String) -> Data {
        [vault, item, type].reduce(into: Data("keyward:item:v1".utf8)) { out, part in
            withUnsafeBytes(of: UInt32(part.utf8.count).bigEndian) { out.append(contentsOf: $0) }
            out.append(contentsOf: part.utf8)
        }
    }
}
