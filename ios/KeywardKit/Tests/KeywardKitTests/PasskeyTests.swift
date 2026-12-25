import CryptoKit
import Foundation
import Testing
@testable import KeywardKit

@Suite struct PasskeyTests {
    private func registered(_ prf: PRFInputs? = nil) throws -> Passkey.Registration {
        try Passkey.register(rpID: "example.com", userHandle: Data([1, 2, 3]), userName: "me", algorithms: [-257, -7], verified: true, prf: prf)
    }

    @Test func aRegisteredPasskeySignsIn() throws {
        let made = try registered()
        let hash = Data(SHA256.hash(data: Data("client data".utf8)))
        let signed = try made.passkey.assert(rpID: "example.com", clientDataHash: hash, allowed: [made.credentialID], verified: true)
        let key = try P256.Signing.PrivateKey(derRepresentation: made.passkey.privateKey).publicKey
        let signature = try P256.Signing.ECDSASignature(derRepresentation: signed.signature)
        #expect(key.isValidSignature(signature, for: signed.authenticatorData + hash))
        #expect(signed.authenticatorData.count == 37)
        #expect(signed.authenticatorData[32] == 0x1d)
        #expect(signed.userHandle == Data([1, 2, 3]))
        #expect(signed.updated == nil)
    }

    @Test func anotherSiteIsRefused() throws {
        let made = try registered()
        #expect(throws: PasskeyError.wrongSite) {
            try made.passkey.assert(rpID: "evil.com", clientDataHash: Data(count: 32), allowed: [], verified: true)
        }
        #expect(!made.passkey.fits(rpID: "sub.example.com", allowed: []))
    }

    @Test func aRealCounterMovesOn() throws {
        var passkey = try registered().passkey
        passkey.counter = 7
        let signed = try passkey.assert(rpID: "example.com", clientDataHash: Data(count: 32), allowed: [], verified: false)
        #expect(signed.updated?.counter == 8)
        #expect(Data(signed.authenticatorData[33..<37]) == Data([0, 0, 0, 8]))
    }

    @Test func theRecordRoundTrips() throws {
        let key = try SymmetricKeyPair.generate()
        let passkey = try registered().passkey
        let record = try passkey.record { try EncString.encrypt(Data($0.utf8), with: key).description }
        let back = Passkey(record: record) { try? String(decoding: EncString($0).decrypt(with: key), as: UTF8.self) }
        #expect(back == passkey)
    }

    @Test func prfIsStableAcrossCeremonies() throws {
        let made = try registered(PRFInputs(first: Data([1]), second: Data([2])))
        let signed = try made.passkey.assert(rpID: "example.com", clientDataHash: Data(count: 32), allowed: [], verified: true,
                                             prf: PRFInputs(first: Data([1])))
        #expect(signed.prf?.first == made.prf?.first)
        #expect(made.prf?.first != made.prf?.second)
    }

    @Test func onlyES256IsMade() {
        #expect(throws: PasskeyError.unsupportedAlgorithm) {
            try Passkey.register(rpID: "a.com", userHandle: Data([1]), userName: nil, algorithms: [-257], verified: true)
        }
    }
}

@Suite struct TOTPTests {
    /// RFC 6238, appendix B.
    @Test(arguments: [(59.0, "94287082"), (1_111_111_109, "07081804"), (20_000_000_000, "65353130")])
    func rfcVectors(_ time: Double, _ code: String) throws {
        let totp = try #require(TOTP("otpauth://totp/a:b?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&digits=8"))
        #expect(totp.code(at: Date(timeIntervalSince1970: time)) == code)
        #expect(totp.issuer == "a" && totp.account == "b")
    }

    @Test(arguments: ["gezd gnbv", "GEZD-GNBV", "GEZD\u{a0}GNBV", "GEZD\u{2013}GNBV\u{200b}\n", "GEZDGNBV======"])
    func separatorsAreSkipped(_ text: String) { #expect(TOTP(text)?.secret == Data("12345".utf8)) }

    @Test(arguments: ["", "not base32!", "otpauth://hotp/a?secret=GEZDGNBV", "otpauth://totp/a?secret=GEZDGNBV&period=0"])
    func nonsenseIsRefused(_ text: String) { #expect(TOTP(text) == nil) }
}

/// Asks the real clouds; run with KW_LIVE=1.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["KW_LIVE"] != nil)) struct LiveCloudTests {
    @Test(arguments: [Server.us, .eu])
    func unknownAccountIsToldApart(_ server: Server) async throws {
        let api = BitwardenAPI(server: server, deviceID: "6a1b1e3e-1f0e-4b2c-9d3e-0a1b2c3d4e5f")
        await #expect(throws: APIError.badPassword) { _ = try await api.login(email: "nobody-kw@example.com", passwordHash: "AAAA") }
    }
}

@Suite struct APITests {
    private func read(_ status: Int, _ body: String, typed: Bool = false) throws -> LoginAnswer {
        try BitwardenAPI.readLogin(status, Data(body.utf8), typedCode: typed)
    }

    @Test func aSecondFactorIsAskedThenRefused() throws {
        let body = #"{"error":"invalid_grant","error_description":"Two factor required.","TwoFactorProviders":["0",1]}"#
        guard case .twoFactor(let providers) = try read(400, body) else { Issue.record("expected a second factor"); return }
        #expect(providers == [0, 1])
        #expect(throws: APIError.badTwoFactor) { try read(400, body, typed: true) }
    }

    @Test func refusalsHaveTheirOwnWords() {
        #expect(throws: APIError.badPassword) { try read(400, #"{"error_description":"invalid_username_or_password"}"#) }
        #expect(throws: APIError.rateLimited) { try read(429, "") }
        #expect(throws: APIError.unreadable) { try read(200, "<html>") }
    }

    @Test func plainHTTPIsRefused() throws {
        #expect(throws: APIError.badServerURL) { try Server(selfHosted: "http://vault.example.com") }
        #expect(try Server(selfHosted: "vault.example.com/").identity.absoluteString == "https://vault.example.com/identity")
    }

    @Test func formValuesAreEscaped() { #expect(BitwardenAPI.escape("a+b&c=d/ё") == "a%2Bb%26c%3Dd%2F%D1%91") }
}
