import CryptoKit
import Foundation
import Testing
@testable import KeywardKit

/// `recovery.json` is keyward-server's `tests/vectors/recovery.json`, the same file for every client.
@Suite struct RecoveryTests {
    private let vectors: JSON

    init() throws {
        let url = try #require(Bundle.module.url(forResource: "recovery", withExtension: "json", subdirectory: "Fixtures"))
        vectors = try JSON.exact(Data(contentsOf: url))
    }

    private func bytes(_ json: JSON) throws -> Data { try #require(json.text.flatMap { Data(base64Encoded: $0) }) }

    private func hex(_ data: some Sequence<UInt8>) -> String { data.map { String(format: "%02x", $0) }.joined() }

    private func finish(_ v: JSON) throws -> RecoveryPhrase.Finish {
        let f = v["finish"]
        return try .init(nonce: bytes(f["nonce"]), authHash: bytes(f["auth_hash"]), kdfSalt: #require(f["kdf_salt"].text),
                         kdfType: #require(f["kdf_type"].text), memoryKiB: #require(f["kdf_memory"].int), iterations: #require(f["kdf_iters"].int),
                         parallelism: #require(f["kdf_parallel"].int), protectedPrivateKey: #require(f["protected_private_key"].text),
                         deviceID: #require(f["device_id"].text))
    }

    @Test func wordsAndEntropyMatchTheVectors() throws {
        #expect(RecoveryWords.all.count == 2048 && RecoveryWords.index.count == 2048)
        let list = vectors["phrases"].array + vectors["accounts"].array
        #expect(list.count == 6)
        for v in list {
            let phrase = try RecoveryPhrase(#require(v["phrase"].text))
            #expect(phrase.words.joined(separator: " ") == v["phrase"].text)
            #expect(phrase.entropy.withBytes { hex($0) } == v["entropy_hex"].text)
        }
    }

    @Test func keysMatchTheVectors() throws {
        for v in vectors["accounts"].array {
            let phrase = try RecoveryPhrase(#require(v["phrase"].text))
            #expect(try phrase.enc.withBytes { Data($0) } == bytes(v["recovery_enc"]))
            #expect(phrase.auth == v["recovery_auth"].text)
            #expect(phrase.authHashHex == v["auth_hash_hex"].text)
            #expect(try phrase.boxKey.rawRepresentation == bytes(v["recovery_box_private"]))
            #expect(try phrase.boxKey.publicKey.rawRepresentation == bytes(v["recovery_public_key"]))
        }
    }

    @Test func theVectorsBlobOpensAndOursOpensBack() throws {
        for v in vectors["accounts"].array {
            let phrase = try RecoveryPhrase(#require(v["phrase"].text)), user = try #require(v["user_id"].text)
            let known = try AccountKeys.Public(box: bytes(v["x25519_public"]), identity: bytes(v["identity_public_key"]))
            let keys = try phrase.open(#require(v["blob"].text), userID: user, expecting: known)
            #expect(try keys.box.rawRepresentation == bytes(v["x25519_private"]))
            #expect(try keys.identity.rawRepresentation == bytes(v["identity_seed"]))

            let blob = try phrase.seal(keys, userID: user)
            #expect(Data(base64Encoded: blob)?.count == 93)
            #expect(try phrase.open(blob, userID: user, expecting: known).box.rawRepresentation == keys.box.rawRepresentation)
            #expect(try phrase.open(blob, userID: user.uppercased(), expecting: known).box.rawRepresentation == keys.box.rawRepresentation)
        }
    }

    @Test func aBlobOfAnotherAccountPhraseOrKeyIsRefused() throws {
        let a = vectors["accounts"].array[0], b = vectors["accounts"].array[1]
        let phrase = try RecoveryPhrase(#require(a["phrase"].text)), other = try RecoveryPhrase(#require(b["phrase"].text))
        let blob = try #require(a["blob"].text), user = try #require(a["user_id"].text)
        let known = try AccountKeys.Public(box: bytes(a["x25519_public"]), identity: bytes(a["identity_public_key"]))
        #expect(throws: CryptoError.macMismatch) { try other.open(blob, userID: user, expecting: known) }
        #expect(throws: CryptoError.macMismatch) { try phrase.open(blob, userID: b["user_id"].text!, expecting: known) }
        let wrongBox = try AccountKeys.Public(box: bytes(b["x25519_public"]), identity: known.identity)
        let wrongIdentity = try AccountKeys.Public(box: known.box, identity: bytes(b["identity_public_key"]))
        #expect(throws: RecoveryError.keysDiffer) { try phrase.open(blob, userID: user, expecting: wrongBox) }
        #expect(throws: RecoveryError.keysDiffer) { try phrase.open(blob, userID: user, expecting: wrongIdentity) }
        var cut = try #require(Data(base64Encoded: blob))
        cut.removeLast()
        #expect(throws: CryptoError.malformed) { try phrase.open(cut.base64EncodedString(), userID: user, expecting: known) }
        #expect(throws: CryptoError.malformed) { try phrase.open("", userID: user, expecting: known) }
    }

    /// CryptoKit's Ed25519 is randomised, so signatures are verified, not compared.
    @Test func signaturesAreOverTheVectorsBytes() throws {
        for v in vectors["accounts"].array {
            let phrase = try RecoveryPhrase(#require(v["phrase"].text)), user = try #require(v["user_id"].text)
            let keys = try AccountKeys(box: .init(rawRepresentation: bytes(v["x25519_private"])), identity: .init(rawRepresentation: bytes(v["identity_seed"])))
            let identity = try Curve25519.Signing.PublicKey(rawRepresentation: bytes(v["identity_public_key"]))

            let pub = try phrase.publicKeyMessage(userID: user)
            #expect(try identity.isValidSignature(bytes(v["recovery_public_key_sig"]), for: pub))
            #expect(try identity.isValidSignature(#require(Data(base64Encoded: phrase.signedPublicKey(keys, userID: user).signature)), for: pub))

            let request = try finish(v)
            #expect(hex(request.fieldsHash) == v["finish"]["fields_sha256_hex"].text)
            #expect(try identity.isValidSignature(bytes(v["finish"]["signature"]), for: request.message(userID: user)))
            #expect(try identity.isValidSignature(#require(Data(base64Encoded: request.signature(keys, userID: user))), for: request.message(userID: user)))
        }
    }

    @Test func aPhraseIsReadHoweverItIsTyped() throws {
        let text = try #require(vectors["accounts"].array[0]["phrase"].text)
        let messy = "\n  " + text.uppercased().replacingOccurrences(of: " ", with: " \t\u{00a0}\n") + " "
        #expect(try RecoveryPhrase(messy).words == RecoveryPhrase(text).words)
    }

    @Test func mistakesAreNamed() throws {
        let words = try RecoveryPhrase(#require(vectors["accounts"].array[0]["phrase"].text)).words
        #expect(throws: RecoveryError.wordCount(23)) { try RecoveryPhrase(words.dropLast().joined(separator: " ")) }
        #expect(throws: RecoveryError.wordCount(25)) { try RecoveryPhrase((words + ["zoo"]).joined(separator: " ")) }
        #expect(throws: RecoveryError.wordCount(0)) { try RecoveryPhrase("  ") }
        var typo = words
        typo[2] = "lair"; typo[23] = "артт"
        #expect(throws: RecoveryError.unknownWords([3, 24])) { try RecoveryPhrase(typo.joined(separator: " ")) }
        var changed = words
        changed[0] = "ability"
        #expect(throws: RecoveryError.checksum) { try RecoveryPhrase(changed.joined(separator: " ")) }
    }

    @Test func aNewPhraseIsRandomAndReadsBack() throws {
        let made = try (0..<200).map { _ in try RecoveryPhrase.random() }
        #expect(Set(made.map(\.authHashHex)).count == 200)
        for phrase in made {
            let again = try RecoveryPhrase(phrase.words.joined(separator: " "))
            #expect(again.entropy.withBytes { Data($0) } == phrase.entropy.withBytes { Data($0) })
        }
    }

    @Test func aPhraseDoesNotLeakIntoLogs() throws {
        let phrase = try RecoveryPhrase.random()
        var dumped = ""
        dump(phrase, to: &dumped)
        for shown in ["\(phrase)", String(reflecting: phrase), dumped] {
            #expect(!shown.contains(phrase.words.prefix(2).joined(separator: " ")) && !shown.contains(phrase.auth))
        }
    }
}
