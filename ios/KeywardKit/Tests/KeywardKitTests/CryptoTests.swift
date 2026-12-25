import Foundation
import Testing
@testable import KeywardKit

private let key = try! SymmetricKeyPair(Data(repeating: 7, count: 64))

@Suite struct CryptoTests {
    /// The same vector as `crates/bw/src/crypto.rs`, computed there by Python's hashlib.
    @Test func pbkdf2MatchesTheDesktopVector() throws {
        let master = try MasterKey.derive(password: "password", email: " Nobody@Example.com ", kdf: .pbkdf2(iterations: 100_000))
        #expect(master.bytes.withBytes { Data($0).base64EncodedString() } == "QVBMpLXA72bJyjN3kbRvA0ipNCz9FkPjA2jmqUUzA8Q=")
        #expect(try master.passwordHash("password") == "9l0bhF2MScUS3qI2Ty/FbiQWgf7rU9s9TyO1BdX6TVc=")
    }

    /// From `web/test/crypto.test.ts`, computed there by OpenSSL's Argon2id.
    @Test func argon2MatchesTheWebVector() throws {
        let master = try MasterKey.derive(password: "password", email: "Nobody@Example.com ",
                                          kdf: .argon2id(iterations: 3, memoryMiB: 64, parallelism: 4))
        #expect(master.bytes.withBytes { Data($0).base64EncodedString() } == "jJdgvHtolAVb7rSmHi3S2VDXilmhAcvmCk13kixFjww=")
        #expect(try master.passwordHash("password") == "wA3GkGqDj5uBTvy52tEGyGRK2p78L2WYqp0nVsm+9YY=")
    }

    /// Bitwarden's new default; computed by hash-wasm and Node's PBKDF2.
    @Test(arguments: [(UInt32(6), UInt32(32), "Qz5ZV0bTqEeoJblP6H72enWPekIdvQ6otbEYvwneDK8="),
                      (UInt32(3), UInt32(64), "X0HbbGRMayb1aBSQ9/LSvXtdZblwhccy6LdGQiJxITo=")])
    func argon2MatchesHashWasm(_ iterations: UInt32, _ memory: UInt32, _ hash: String) throws {
        let password = "correct horse battery"
        let master = try MasterKey.derive(password: password, email: "nobody@example.com",
                                          kdf: .argon2id(iterations: iterations, memoryMiB: memory, parallelism: 4))
        #expect(try master.passwordHash(password) == hash)
    }

    @Test func stretchMatchesTheWebVector() throws {
        let master = MasterKey(bytes: SecretBytes(Data(base64Encoded: "QVBMpLXA72bJyjN3kbRvA0ipNCz9FkPjA2jmqUUzA8Q=")!))
        let raw = master.stretch().rawData()
        #expect(raw.prefix(32).base64EncodedString() == "cxXjuSHNSWjqtN7J/aWApXYA9XtetJBfTQCPuaftSzc=")
        #expect(raw.suffix(32).base64EncodedString() == "4BY7PJAwWnZ+HEH1MXJRu4PnMXjQwku9x2sqfV/VzhA=")
    }

    @Test(arguments: [Data(), Data("secret".utf8), Data([0, 255, 13, 10, 200])])
    func roundTrip(_ plain: Data) throws {
        let sealed = try EncString.encrypt(plain, with: key)
        #expect(try EncString(sealed.description) == sealed)
        #expect(try sealed.decrypt(with: key) == plain)
    }

    @Test func aWrongKeyFailsOnTheMac() throws {
        let sealed = try EncString.encrypt(Data("secret".utf8), with: key)
        let other = try SymmetricKeyPair(Data(repeating: 9, count: 64))
        #expect(throws: CryptoError.macMismatch) { try sealed.decrypt(with: other) }
    }

    @Test func tamperingIsDetected() throws {
        guard case .symmetric(let iv, var ct, let mac) = try EncString.encrypt(Data("secret".utf8), with: key) else { return }
        ct[0] ^= 1
        #expect(throws: CryptoError.macMismatch) { try EncString.symmetric(iv: iv, ct: ct, mac: mac).decrypt(with: key) }
    }

    @Test(arguments: ["", "hello", "2.only", "9.YWJj", "5.Y3Q=|bWFj", "6.Y3Q=|bWFj"])
    func malformedIsRefused(_ text: String) {
        #expect(throws: CryptoError.self) { try EncString(text) }
    }

    @Test(arguments: [
        Kdf.pbkdf2(iterations: 1), .pbkdf2(iterations: .max),
        .argon2id(iterations: 1, memoryMiB: 64, parallelism: 4),
        .argon2id(iterations: 3, memoryMiB: 1025, parallelism: 4),
        .argon2id(iterations: 3, memoryMiB: 64, parallelism: 0),
    ])
    func dangerousKdfsAreRefused(_ kdf: Kdf) {
        #expect(throws: CryptoError.kdfOutOfRange) { try kdf.checked() }
    }
}
