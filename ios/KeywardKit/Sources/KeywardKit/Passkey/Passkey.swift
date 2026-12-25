import CryptoKit
import Foundation

public enum PasskeyError: Error, Equatable {
    case damaged
    case unsupportedKey
    case unsupportedAlgorithm
    case wrongSite
    case alreadyExists
}

extension Data {
    public init?(base64URL text: String) {
        var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.hasSuffix("=") { s.removeLast() }
        s += String(repeating: "=", count: (4 - s.count % 4) % 4)
        self.init(base64Encoded: s)
    }

    public var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

public struct PRFInputs: Equatable, Sendable {
    public var first: Data
    public var second: Data?
    public init(first: Data, second: Data? = nil) { self.first = first; self.second = second }
}

/// A login's passkey with its values decrypted, in Bitwarden's record format
/// (`crates/vault/src/passkey.rs`), so official clients can use it too.
public struct Passkey: Equatable, Sendable {
    /// A GUID, or `b64.` plus base64url for identifiers that are not 16 bytes.
    public var credentialID: String
    public var rpID: String
    public var rpName: String?
    public var userHandle: Data?
    public var userName: String?
    public var userDisplayName: String?
    public var counter: UInt32
    public var discoverable: Bool
    public var creationDate: String?
    /// PKCS#8 DER.
    var privateKey: Data

    public var rawID: Data? { Self.rawID(credentialID) }

    static func rawID(_ stored: String) -> Data? {
        if stored.hasPrefix("b64.") { return Data(base64URL: String(stored.dropFirst(4))) }
        guard let uuid = UUID(uuidString: stored) else { return nil }
        return withUnsafeBytes(of: uuid.uuid) { Data($0) }
    }

    public func fits(rpID: String, allowed: [Data]) -> Bool {
        guard self.rpID.caseInsensitiveCompare(rpID) == .orderedSame else { return false }
        if allowed.isEmpty { return discoverable }
        return rawID.map(allowed.contains) ?? false
    }

    // MARK: Record

    public init?(record: JSON, decrypt: (String) -> String?) {
        func field(_ name: String) -> String? { record[name].text.flatMap(decrypt).flatMap { $0.isEmpty ? nil : $0 } }
        guard let id = field("credentialId"), let rpID = field("rpId"),
              let key = field("keyValue").flatMap({ Data(base64URL: $0) }) else { return nil }
        credentialID = id
        self.rpID = rpID
        privateKey = key
        rpName = field("rpName")
        userHandle = field("userHandle").flatMap { Data(base64URL: $0) }
        userName = field("userName")
        userDisplayName = field("userDisplayName")
        counter = field("counter").flatMap(UInt32.init) ?? 0
        discoverable = field("discoverable") == "true"
        creationDate = record["creationDate"].text
    }

    public func record(encrypt: (String) throws -> String) throws -> JSON {
        var out: JSON = [:]
        let values: [(String, String?)] = [
            ("credentialId", credentialID), ("keyType", "public-key"), ("keyAlgorithm", "ECDSA"), ("keyCurve", "P-256"),
            ("keyValue", privateKey.base64URL), ("rpId", rpID), ("rpName", rpName),
            ("userHandle", userHandle?.base64URL), ("userName", userName), ("userDisplayName", userDisplayName),
            ("counter", String(counter)), ("discoverable", discoverable ? "true" : "false"),
        ]
        for (name, value) in values {
            out[name] = JSON(try value.flatMap { $0.isEmpty ? nil : try encrypt($0) })
        }
        out["creationDate"] = JSON(creationDate)
        return out
    }

    // MARK: Ceremonies

    public struct Assertion: Sendable {
        public let credentialID: Data
        public let authenticatorData: Data
        public let signature: Data
        public let userHandle: Data
        public let prf: (first: Data, second: Data?)?
        /// Set when the passkey keeps a real counter: save it before the signature leaves.
        public let updated: Passkey?
    }

    public struct Registration: Sendable {
        public let passkey: Passkey
        public let credentialID: Data
        public let attestationObject: Data
        public let prf: (first: Data, second: Data?)?
    }

    public func assert(rpID: String, clientDataHash: Data, allowed: [Data], verified: Bool, prf: PRFInputs? = nil) throws -> Assertion {
        guard self.rpID.caseInsensitiveCompare(rpID) == .orderedSame,
              allowed.isEmpty || rawID.map(allowed.contains) == true else { throw PasskeyError.wrongSite }
        guard let rawID else { throw PasskeyError.damaged }
        let key = try signingKey()
        var updated: Passkey?
        if counter > 0 {
            updated = self
            updated?.counter = counter == .max ? .max : counter + 1
        }
        let auth = Self.authenticatorData(rpID: rpID, verified: verified, counter: updated?.counter ?? 0)
        return Assertion(
            credentialID: rawID, authenticatorData: auth,
            signature: try key.signature(for: auth + clientDataHash).derRepresentation,
            userHandle: userHandle ?? Data(), prf: prf.map { Self.evaluate($0, key: key) }, updated: updated)
    }

    public static func register(
        rpID: String, rpName: String? = nil, userHandle: Data, userName: String?, userDisplayName: String? = nil,
        algorithms: [Int], verified: Bool, prf: PRFInputs? = nil, now: Date = .now
    ) throws -> Registration {
        guard algorithms.contains(-7) else { throw PasskeyError.unsupportedAlgorithm }
        let key = P256.Signing.PrivateKey()
        let uuid = UUID()
        let rawID = withUnsafeBytes(of: uuid.uuid) { Data($0) }
        let passkey = Passkey(
            credentialID: uuid.uuidString.lowercased(), rpID: rpID, rpName: rpName, userHandle: userHandle,
            userName: userName, userDisplayName: userDisplayName, counter: 0, discoverable: true,
            creationDate: now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true)),
            privateKey: key.derRepresentation)

        let point = key.publicKey.rawRepresentation
        var cose = CBOR()
        cose.map(5)
        cose.int(1); cose.int(2)
        cose.int(3); cose.int(-7)
        cose.int(-1); cose.int(1)
        cose.int(-2); cose.bytes(point.prefix(32))
        cose.int(-3); cose.bytes(point.suffix(32))

        // An all-zero AAGUID: with `none` attestation the authenticator does not name itself.
        let attested = Data(count: 16) + UInt16(rawID.count).bigEndianData + rawID + cose.data
        let auth = authenticatorData(rpID: rpID, verified: verified, counter: 0, attested: attested)
        var object = CBOR()
        object.map(3)
        object.text("fmt"); object.text("none")
        object.text("attStmt"); object.map(0)
        object.text("authData"); object.bytes(auth)

        return Registration(passkey: passkey, credentialID: rawID, attestationObject: object.data,
                            prf: prf.map { evaluate($0, key: key) })
    }

    private init(credentialID: String, rpID: String, rpName: String?, userHandle: Data?, userName: String?,
                 userDisplayName: String?, counter: UInt32, discoverable: Bool, creationDate: String?, privateKey: Data) {
        self.credentialID = credentialID
        self.rpID = rpID
        self.rpName = rpName
        self.userHandle = userHandle
        self.userName = userName
        self.userDisplayName = userDisplayName
        self.counter = counter
        self.discoverable = discoverable
        self.creationDate = creationDate
        self.privateKey = privateKey
    }

    private func signingKey() throws -> P256.Signing.PrivateKey {
        do { return try P256.Signing.PrivateKey(derRepresentation: privateKey) } catch { throw PasskeyError.unsupportedKey }
    }

    static func authenticatorData(rpID: String, verified: Bool, counter: UInt32, attested: Data? = nil) -> Data {
        // User present, backup eligible, backed up; then user verified and attested data.
        let flags: UInt8 = 0x01 | 0x08 | 0x10 | (verified ? 0x04 : 0) | (attested == nil ? 0 : 0x40)
        return Data(SHA256.hash(data: Data(rpID.utf8))) + [flags] + counter.bigEndianData + (attested ?? Data())
    }

    /// The same derivation as the desktop: a site must get the same secret from either.
    private static func evaluate(_ inputs: PRFInputs, key: P256.Signing.PrivateKey) -> (first: Data, second: Data?) {
        let master = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: key.rawRepresentation), info: Data("keyward webauthn prf v1".utf8), outputByteCount: 32)
        func output(_ salt: Data) -> Data {
            let hashed = SHA256.hash(data: Data("WebAuthn PRF".utf8) + [0] + salt)
            return Data(HMAC<SHA256>.authenticationCode(for: Data(hashed), using: master))
        }
        return (output(inputs.first), inputs.second.map(output))
    }
}

extension FixedWidthInteger {
    var bigEndianData: Data { withUnsafeBytes(of: bigEndian) { Data($0) } }
}

struct CBOR {
    private(set) var data = Data()

    private mutating func head(_ major: UInt8, _ n: Int) {
        let m = major << 5
        switch n {
        case 0...23: data.append(m | UInt8(n))
        case 24...0xff: data.append(contentsOf: [m | 24, UInt8(n)])
        case 0x100...0xffff: data.append(m | 25); data.append(UInt16(n).bigEndianData)
        default: data.append(m | 26); data.append(UInt32(n).bigEndianData)
        }
    }

    mutating func int(_ v: Int) { v >= 0 ? head(0, v) : head(1, -1 - v) }
    mutating func bytes(_ v: Data) { head(2, v.count); data.append(v) }
    mutating func text(_ v: String) { head(3, v.utf8.count); data.append(Data(v.utf8)) }
    mutating func map(_ count: Int) { head(5, count) }
}
