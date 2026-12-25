import CryptoKit
import Foundation

/// A one-time code from what a login keeps: a bare base32 secret, an
/// `otpauth://` address or `steam://SECRET`.
public struct TOTP: Equatable, Sendable {
    public enum Algorithm: String, Sendable { case sha1 = "SHA1", sha256 = "SHA256", sha512 = "SHA512" }

    public let secret: Data
    public let algorithm: Algorithm
    public let digits: Int
    public let period: Int
    public let steam: Bool
    public let issuer: String?
    public let account: String?

    public init?(_ stored: String) {
        let text = stored.trimmingCharacters(in: .whitespacesAndNewlines)
        var secretText = text
        var algorithm = Algorithm.sha1, digits = 6, period = 30, steam = false
        var issuer: String?, account: String?

        if text.lowercased().hasPrefix("steam://") {
            secretText = String(text.dropFirst(8))
            steam = true
            digits = 5
        } else if text.lowercased().hasPrefix("otpauth://") {
            guard let url = URLComponents(string: text), url.host?.lowercased() == "totp" else { return nil }
            var query: [String: String] = [:]
            for item in url.queryItems ?? [] { query[item.name.lowercased()] = item.value }
            guard let s = query["secret"] else { return nil }
            secretText = s
            if let name = query["algorithm"] {
                guard let known = Algorithm(rawValue: name.uppercased().replacingOccurrences(of: "-", with: "")) else { return nil }
                algorithm = known
            }
            if let value = query["digits"] {
                guard let n = Int(value), (5...10).contains(n) else { return nil }
                digits = n
            }
            if let value = query["period"] {
                guard let n = Int(value), (1...3600).contains(n) else { return nil }
                period = n
            }
            let label = url.path.drop { $0 == "/" }.split(separator: ":", maxSplits: 1).map(String.init)
            account = label.last?.trimmingCharacters(in: .whitespaces)
            issuer = query["issuer"] ?? (label.count == 2 ? label[0] : nil)
        }
        guard let secret = Self.base32(secretText), !secret.isEmpty else { return nil }
        self.secret = secret
        self.algorithm = algorithm
        self.digits = digits
        self.period = period
        self.steam = steam
        self.issuer = issuer
        self.account = account
    }

    public func code(at date: Date = .now) -> String {
        let counter = UInt64(max(0, date.timeIntervalSince1970)) / UInt64(period)
        let key = SymmetricKey(data: secret), message = counter.bigEndianData
        let mac = switch algorithm {
        case .sha1: Data(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: key))
        case .sha256: Data(HMAC<SHA256>.authenticationCode(for: message, using: key))
        case .sha512: Data(HMAC<SHA512>.authenticationCode(for: message, using: key))
        }
        let offset = Int(mac[mac.count - 1] & 0x0f)
        var value = mac[offset..<offset + 4].reduce(UInt64(0)) { $0 << 8 | UInt64($1) } & 0x7fff_ffff
        if steam {
            let alphabet = Array("23456789BCDFGHJKMNPQRTVWXY")
            return String((0..<digits).map { _ in
                defer { value /= UInt64(alphabet.count) }
                return alphabet[Int(value % UInt64(alphabet.count))]
            })
        }
        let modulus = (0..<digits).reduce(UInt64(1)) { n, _ in n * 10 }
        let text = String(value % modulus)
        return String(repeating: "0", count: digits - text.count) + text
    }

    public func remaining(at date: Date = .now) -> TimeInterval {
        Double(period) - date.timeIntervalSince1970.truncatingRemainder(dividingBy: Double(period))
    }

    static func base32(_ data: Data) -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var out = "", buffer: UInt32 = 0, bits = 0
        for byte in data {
            buffer = buffer << 8 | UInt32(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                out.append(alphabet[Int(buffer >> UInt32(bits) & 31)])
            }
            buffer &= (1 << UInt32(bits)) - 1
        }
        if bits > 0 { out.append(alphabet[Int(buffer << UInt32(5 - bits) & 31)]) }
        return out
    }

    /// Secrets copied from a page bring its spaces and dashes along, some of them invisible.
    private static func isSeparator(_ c: Unicode.Scalar) -> Bool {
        switch c.properties.generalCategory {
        case .spaceSeparator, .lineSeparator, .paragraphSeparator, .control, .format, .dashPunctuation: true
        default: false
        }
    }

    static func base32(_ text: String) -> Data? {
        var out = Data(), buffer: UInt32 = 0, bits = 0
        for c in text.uppercased().unicodeScalars where c != "=" && !isSeparator(c) {
            let v: UInt32
            switch c {
            case "A"..."Z": v = c.value - 65
            case "2"..."7": v = c.value - 24
            default: return nil
            }
            buffer = buffer << 5 | v
            bits += 5
            if bits >= 8 {
                bits -= 8
                out.append(UInt8(truncatingIfNeeded: buffer >> UInt32(bits)))
                buffer &= (1 << UInt32(bits)) - 1
            }
        }
        return out
    }
}
