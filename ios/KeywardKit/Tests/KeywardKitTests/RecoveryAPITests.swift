import CryptoKit
import Foundation
import Testing
@testable import KeywardKit

@Suite struct RecoveryAPITests {
    private let vectors: JSON

    init() throws {
        let url = try #require(Bundle.module.url(forResource: "recovery", withExtension: "json", subdirectory: "Fixtures"))
        vectors = try JSON.exact(Data(contentsOf: url))
    }

    private func bytes(_ json: JSON) throws -> Data { try #require(json.text.flatMap { Data(base64Encoded: $0) }) }

    // MARK: - The blob opens without the public_key envelope; another identity key stops it

    @Test func openRecoveryBlobSucceedsWithoutEnvelope() throws {
        let v = vectors["accounts"].array[0]
        let phrase = try RecoveryPhrase(#require(v["phrase"].text))
        let opened = RecoveryOpenResult(
            userID: v["user_id"].text!, email: "test@example.com",
            blob: v["blob"].text!, publicKeyEnvelope: "", // empty envelope
            identityPublicKey: v["identity_public_key"].text!,
            recoveryPublicKey: "", recoveryPublicKeySig: "", state: "active",
            nonce: Data(repeating: 0, count: 32).base64EncodedString()
        )
        // Should succeed: envelope is not checked in openRecoveryBlob
        let keys = try openRecoveryBlob(phrase: phrase, opened: opened)
        #expect(try keys.box.rawRepresentation == Data(base64Encoded: v["x25519_private"].text!)!)
    }

    @Test func openRecoveryBlobRefusesWrongIdentityKey() throws {
        let a = vectors["accounts"].array[0], b = vectors["accounts"].array[1]
        let phrase = try RecoveryPhrase(#require(a["phrase"].text))
        let opened = RecoveryOpenResult(
            userID: a["user_id"].text!, email: "test@example.com",
            blob: a["blob"].text!, publicKeyEnvelope: "",
            identityPublicKey: b["identity_public_key"].text!, // wrong identity key
            recoveryPublicKey: "", recoveryPublicKeySig: "", state: "active",
            nonce: Data(repeating: 0, count: 32).base64EncodedString()
        )
        #expect(throws: RecoveryError.keysDiffer) { try openRecoveryBlob(phrase: phrase, opened: opened) }
    }

    @Test func openRecoveryBlobRefusesWrongPhrase() throws {
        let a = vectors["accounts"].array[0], b = vectors["accounts"].array[1]
        let wrongPhrase = try RecoveryPhrase(#require(b["phrase"].text))
        let opened = RecoveryOpenResult(
            userID: a["user_id"].text!, email: "test@example.com",
            blob: a["blob"].text!, publicKeyEnvelope: "",
            identityPublicKey: a["identity_public_key"].text!,
            recoveryPublicKey: "", recoveryPublicKeySig: "", state: "active",
            nonce: Data(repeating: 0, count: 32).base64EncodedString()
        )
        #expect(throws: CryptoError.macMismatch) { try openRecoveryBlob(phrase: wrongPhrase, opened: opened) }
    }

    // MARK: - State mapping

    @Test func stateFromJsonMapsAllValues() {
        func state(_ raw: String) -> RecoveryKeyState? {
            RecoveryKeyState.from(.object(["state": .string(raw)]))
        }
        #expect(state("missing")?.status == .missing)
        #expect(state("pending")?.status == .pending)
        #expect(state("active")?.status == .active)
        #expect(state("unknown") == nil)
    }

    @Test func stateFromJsonAbsentFieldReturnsNil() {
        // An older server that sends no recovery_key field.
        #expect(RecoveryKeyState.from(.null) == nil)
        #expect(RecoveryKeyState.from(.object([:] as [String: JSON])) == nil)
    }

    @Test func stateFromJsonPreservesOptionalFields() {
        let j: JSON = .object([
            "state": .string("active"),
            "id": .string("abc"),
            "confirmed_at": .string("2024-01-01T00:00:00Z"),
            "pending_id": .string("def"),
            "pending_since": .string("2024-01-02T00:00:00Z"),
        ])
        let s = RecoveryKeyState.from(j)
        #expect(s?.id == "abc")
        #expect(s?.confirmedAt == "2024-01-01T00:00:00Z")
        #expect(s?.pendingId == "def")
        #expect(s?.pendingSince == "2024-01-02T00:00:00Z")
    }

    @Test func stateFromJsonMissingStateIsAllNils() {
        let j: JSON = .object(["state": .string("missing")])
        let s = RecoveryKeyState.from(j)
        #expect(s?.id == nil && s?.confirmedAt == nil && s?.pendingId == nil && s?.pendingSince == nil)
    }

    // MARK: - Trap 6: 401 error codes are not retried as session errors

    @Test func apiErrorMappingInvalidCredentials() throws {
        // Check class: invalid_credentials → APIError.badPassword (not .unauthorized)
        var threw = false
        do {
            try KeywardAPI.check(401, Data("""
            {"error":{"code":"invalid_credentials","message":"bad password"}}
            """.utf8))
        } catch APIError.badPassword { threw = true }
        catch { }
        #expect(threw, "invalid_credentials must throw APIError.badPassword")
    }

    @Test func apiErrorMappingSecondFactorRequired() {
        var threw = false
        do {
            try KeywardAPI.check(401, Data("""
            {"error":{"code":"second_factor_required","message":"code needed"}}
            """.utf8))
        } catch APIError.badTwoFactor { threw = true }
        catch { }
        #expect(threw, "second_factor_required must throw APIError.badTwoFactor")
    }

    @Test func apiErrorMappingSecondFactorInvalid() {
        var threw = false
        do {
            try KeywardAPI.check(401, Data("""
            {"error":{"code":"second_factor_invalid","message":"wrong code"}}
            """.utf8))
        } catch APIError.badTwoFactor { threw = true }
        catch { }
        #expect(threw, "second_factor_invalid must throw APIError.badTwoFactor")
    }

    // MARK: - Finish message is signed correctly

    @Test func finishSignatureMatchesVectors() throws {
        for v in vectors["accounts"].array {
            let f = v["finish"]
            let userID = try #require(v["user_id"].text)
            let finish = try RecoveryPhrase.Finish(
                nonce: #require(f["nonce"].text.flatMap { Data(base64Encoded: $0) }),
                authHash: #require(f["auth_hash"].text.flatMap { Data(base64Encoded: $0) }),
                kdfSalt: #require(f["kdf_salt"].text),
                kdfType: #require(f["kdf_type"].text),
                memoryKiB: #require(f["kdf_memory"].int),
                iterations: #require(f["kdf_iters"].int),
                parallelism: #require(f["kdf_parallel"].int),
                protectedPrivateKey: #require(f["protected_private_key"].text),
                deviceID: #require(f["device_id"].text)
            )
            let identity = try Curve25519.Signing.PublicKey(rawRepresentation: bytes(v["identity_public_key"]))
            let vectorSig = try bytes(f["signature"])
            #expect(identity.isValidSignature(vectorSig, for: finish.message(userID: userID)),
                    "vector signature validates")
        }
    }

    // MARK: - Refusals and lost answers

    @Test func refusalsOfThePhraseHaveTheirOwnErrors() {
        func thrown(_ status: Int, _ code: String) -> (any Error)? {
            do { try KeywardAPI.check(status, Data(#"{"error":{"code":"\#(code)","message":"m"}}"#.utf8)); return nil } catch { return error }
        }
        if case RecoveryFlowError.phraseUnknown? = thrown(404, "recovery_unknown") {} else { Issue.record("recovery_unknown") }
        if case RecoveryFlowError.phraseGone? = thrown(404, "recovery_key_gone") {} else { Issue.record("recovery_key_gone") }
        if case RecoveryFlowError.phraseMismatch? = thrown(403, "recovery_mismatch") {} else { Issue.record("recovery_mismatch") }
        if case RecoveryFlowError.pendingExists? = thrown(409, "recovery_pending_exists") {} else { Issue.record("recovery_pending_exists") }
        if case RecoveryFlowError.expired? = thrown(409, "recovery_nonce_invalid") {} else { Issue.record("recovery_nonce_invalid") }
    }

    @Test func onlyAnAnswerThatIsNotKeywardsOwnMayHideASavedPassword() {
        for error in [APIError.unreachable("x"), .unreadable, .status(500), .status(502), .status(504)] { #expect(mayBeSaved(error)) }
        #expect(mayBeSaved(DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "a page of a proxy"))))
        for error in [APIError.status(404), .refused("x"), .badPassword, .conflict, .rateLimited] { #expect(!mayBeSaved(error)) }
        #expect(!mayBeSaved(RecoveryFlowError.phraseUnknown))
        #expect(throws: APIError.status(502)) { try KeywardAPI.check(502, Data(#"{"error":{"message":"bad gateway"}}"#.utf8)) }
    }

    @Test func recoveryNeverWeakensTheKeyDerivation() throws {
        let salt = Data(repeating: 1, count: 16), other = Data(repeating: 2, count: 16)
        func salted(_ i: UInt32, _ m: UInt32, _ p: UInt32, _ s: Data) -> Kdf { .salted(iterations: i, memoryKiB: m, parallelism: p, salt: s) }
        #expect(try recoveryKdf(server: salted(3, 65_536, 1, other), known: nil, salt: salt) == salted(3, 65_536, 4, salt))
        #expect(try recoveryKdf(server: salted(5, 131_072, 4, other), known: nil, salt: salt) == salted(5, 131_072, 4, salt))
        // A server that names less than this phone has seen is not believed.
        #expect(try recoveryKdf(server: salted(3, 65_536, 4, other), known: salted(6, 262_144, 2, other), salt: salt) == salted(6, 262_144, 4, salt))
    }

    @Test func theMarkIsTheOneOtherClientsShow() throws {
        let v = vectors["accounts"].array[0]
        #expect(try RecoveryPhrase(#require(v["phrase"].text)).mark == v["auth_hash_hex"].text!.prefix(4).uppercased())
    }
}
