import CryptoKit
import Foundation

/// The material of an SSH key item, kept as the other clients of the vault keep it: the private key in OpenSSH's
/// format without a passphrase, since the vault is what encrypts it, the line of the public key, and the fingerprint.
public struct SSHKey: Equatable, Sendable {
    public enum Algorithm: Sendable { case ed25519, rsa4096 }

    public enum Problem: Error, Equatable, CaseIterable {
        case empty
        /// The public half was given.
        case isPublic
        /// Opening one takes bcrypt-pbkdf, which neither the system nor a library linked into the app has.
        case hasPassphrase
        case damaged
        case unsupported
    }

    public let privateKey: String
    public let publicKey: String
    public let fingerprint: String

    /// The kind that the line of a public key names, as people call it.
    public static func algorithm(of publicKey: String) -> String? {
        guard let name = publicKey.split(whereSeparator: \.isWhitespace).first.map(String.init) else { return nil }
        return ["ssh-ed25519": "Ed25519", "ssh-rsa": "RSA", "ecdsa-sha2-nistp256": "ECDSA P-256", "ecdsa-sha2-nistp384": "ECDSA P-384",
                "ecdsa-sha2-nistp521": "ECDSA P-521", "sk-ssh-ed25519@openssh.com": "Ed25519 (FIDO)", "sk-ecdsa-sha2-nistp256@openssh.com": "ECDSA (FIDO)"][name] ?? name
    }

    /// RSA takes seconds: not for the main thread.
    public static func generate(_ algorithm: Algorithm, comment: String = "") throws -> SSHKey {
        switch algorithm {
        case .ed25519:
            let key = Curve25519.Signing.PrivateKey(), open = key.publicKey.rawRepresentation
            return try SSHKey(name: "ssh-ed25519", open: [open], closed: [open, key.rawRepresentation + open], comment: comment)
        case .rsa4096: return try rsa(RSAPrivateKey.generate(bits: 4096), comment: comment)
        }
    }

    /// OpenSSH's own format, or RSA in PEM (PKCS#1, PKCS#8). The public half is worked out from the private one.
    public static func read(_ text: String) throws -> SSHKey {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw Problem.empty }
        if text.hasPrefix("ssh-") || text.hasPrefix("ecdsa-") || text.hasPrefix("sk-") { throw Problem.isPublic }
        if text.contains("ENCRYPTED") { throw Problem.hasPassphrase }
        do {
            if let body = try body(text, "OPENSSH PRIVATE KEY") { return try openSSH(body) }
            if let body = try body(text, "RSA PRIVATE KEY") { return try rsa(RSAPrivateKey(pkcs1: body)) }
            if let body = try body(text, "PRIVATE KEY") {
                guard RSAPrivateKey.isRSA(pkcs8: body) else { throw Problem.unsupported }
                return try rsa(RSAPrivateKey(pkcs8: body))
            }
        } catch is CryptoError { throw Problem.damaged }
        throw Problem.unsupported
    }

    /// Without regard to line breaks: a field of one line loses them.
    private static func body(_ text: String, _ label: String) throws -> Data? {
        guard let start = text.range(of: "-----BEGIN \(label)-----") else { return nil }
        guard let end = text.range(of: "-----END \(label)-----", range: start.upperBound..<text.endIndex),
              let data = Data(base64Encoded: String(text[start.upperBound..<end.lowerBound].filter { !$0.isWhitespace })) else { throw Problem.damaged }
        return data
    }

    // MARK: RSA

    private static func rsa(_ key: RSAPrivateKey, comment: String = "") throws -> SSHKey {
        try tryOut(key)
        var outer = DERReader(try key.pkcs1())
        var body = DERReader(try outer.read(0x30))
        _ = try body.read(0x02)
        // n, e, d, p, q, dp, dq, q⁻¹ mod p. The integers of DER and of SSH are written alike.
        let n = try (0..<8).map { _ in try body.read(0x02) }
        return try SSHKey(name: "ssh-rsa", open: [n[1], n[0]], closed: [n[0], n[1], n[2], n[7], n[3], n[4]], comment: comment)
    }

    /// Numbers that are not one key would give a public half nobody can sign for.
    private static func tryOut(_ key: RSAPrivateKey) throws {
        let probe = try Random.bytes(16)
        guard try key.decrypt(key.encrypt(probe), sha256: false) == probe else { throw Problem.damaged }
    }

    // MARK: OpenSSH's format

    private static let magic = Data("openssh-key-v1\0".utf8)

    private init(name: String, open: [Data], closed: [Data], comment: String) throws {
        // One line: a break would end the public key too early.
        let comment = comment.components(separatedBy: .controlCharacters).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        var blob = Data(), inside = Data()
        for part in [Data(name.utf8)] + open { blob.append(sshString: part) }
        let check = try Random.bytes(4)
        inside.append(check + check)
        for part in [Data(name.utf8)] + closed + [Data(comment.utf8)] { inside.append(sshString: part) }
        inside.append(contentsOf: (0..<UInt8((8 - inside.count % 8) % 8)).map { $0 + 1 })
        var file = Self.magic
        for part in ["none", "none", ""] { file.append(sshString: Data(part.utf8)) }
        file.append(contentsOf: [0, 0, 0, 1])
        file.append(sshString: blob)
        file.append(sshString: inside)
        var lines = file.base64EncodedString()[...], out = "-----BEGIN OPENSSH PRIVATE KEY-----\n"
        while !lines.isEmpty { out += lines.prefix(70) + "\n"; lines = lines.dropFirst(70) }
        privateKey = out + "-----END OPENSSH PRIVATE KEY-----\n"
        publicKey = [name, blob.base64EncodedString(), comment].filter { !$0.isEmpty }.joined(separator: " ")
        fingerprint = "SHA256:" + Data(SHA256.hash(data: blob)).base64EncodedString().replacing("=", with: "")
    }

    private static func openSSH(_ file: Data) throws -> SSHKey {
        guard file.starts(with: magic) else { throw Problem.damaged }
        var file = SSHReader(file.dropFirst(magic.count))
        let cipher = try file.string()
        _ = try file.string()
        _ = try file.string()
        guard cipher == Data("none".utf8) else { throw Problem.hasPassphrase }
        guard try file.number() == 1 else { throw Problem.unsupported }
        let blob = try file.string()
        var inside = SSHReader(try file.string())
        guard try inside.number() == inside.number() else { throw Problem.damaged }
        let name = String(decoding: try inside.string(), as: UTF8.self)
        let open: [Data], closed: [Data]
        switch name {
        case "ssh-ed25519":
            closed = [try inside.string(), try inside.string()]
            open = [try Curve25519.Signing.PrivateKey(rawRepresentation: closed[1].prefix(32)).publicKey.rawRepresentation]
            guard closed == [open[0], closed[1].prefix(32) + open[0]] else { throw Problem.damaged }
        case "ssh-rsa":
            closed = try (0..<6).map { _ in try inside.string() }
            open = [closed[1], closed[0]]
            try tryOut(RSAPrivateKey(n: closed[0], e: closed[1], d: closed[2], p: closed[4], q: closed[5], inverse: closed[3]))
        case "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521":
            closed = [try inside.string(), try inside.string(), try inside.string()]
            open = [closed[0], try point(name, closed[2])]
            guard closed[0] == Data(name.dropFirst("ecdsa-sha2-".count).utf8), closed[1] == open[1] else { throw Problem.damaged }
        default: throw Problem.unsupported
        }
        let key = try SSHKey(name: name, open: open, closed: closed, comment: String(decoding: inside.string(), as: UTF8.self))
        // What the server is given has to be the pair of what signs.
        guard key.publicKey.split(separator: " ")[1] == blob.base64EncodedString() else { throw Problem.damaged }
        return key
    }

    /// The public point of a number on one of the NIST curves.
    private static func point(_ name: String, _ number: Data) throws -> Data {
        let size = name.hasSuffix("256") ? 32 : name.hasSuffix("384") ? 48 : 66
        let number = Data(number.drop { $0 == 0 })
        guard number.count <= size else { throw Problem.damaged }
        let raw = Data(count: size - number.count) + number
        return switch size {
        case 32: try P256.Signing.PrivateKey(rawRepresentation: raw).publicKey.x963Representation
        case 48: try P384.Signing.PrivateKey(rawRepresentation: raw).publicKey.x963Representation
        default: try P521.Signing.PrivateKey(rawRepresentation: raw).publicKey.x963Representation
        }
    }
}

private extension Data {
    mutating func append(sshString part: Data) {
        append(contentsOf: Swift.withUnsafeBytes(of: UInt32(part.count).bigEndian, Array.init))
        append(part)
    }
}

private struct SSHReader {
    private var rest: Data

    init(_ data: Data) { rest = data }

    mutating func number() throws -> Int {
        guard rest.count >= 4 else { throw SSHKey.Problem.damaged }
        defer { rest = rest.dropFirst(4) }
        return rest.prefix(4).reduce(0) { $0 << 8 | Int($1) }
    }

    mutating func string() throws -> Data {
        let length = try number()
        guard rest.count >= length else { throw SSHKey.Problem.damaged }
        defer { rest = rest.dropFirst(length) }
        return Data(rest.prefix(length))
    }
}
