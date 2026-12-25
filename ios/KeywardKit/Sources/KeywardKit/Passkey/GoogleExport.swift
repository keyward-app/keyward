import Foundation

/// One QR code of Google Authenticator's "Transfer accounts". A big export is
/// several codes sharing a `batch`.
public struct GoogleExport: Sendable {
    public struct Entry: Sendable {
        public let issuer: String?
        public let account: String
        /// `nil` when keyward cannot make this code: a counter-based one or MD5.
        public let address: String?
        public var totp: TOTP? { address.flatMap(TOTP.init) }
    }

    public let entries: [Entry]
    public let part: Int
    public let parts: Int
    public let batch: UInt64

    public init?(_ text: String) {
        let prefix = "otpauth-migration://offline?data="
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.lowercased().hasPrefix(prefix),
              let base64 = String(text.dropFirst(prefix.count)).removingPercentEncoding,
              let data = Data(base64Encoded: base64), !data.isEmpty,
              let fields = Self.fields(data) else { return nil }
        var entries: [Entry] = [], part = 0, parts = 1, batch: UInt64 = 0
        for field in fields {
            switch (field.number, field.value) {
            case (1, .bytes(let raw)):
                guard let entry = Self.entry(raw) else { return nil }
                entries.append(entry)
            case (3, .varint(let n)): parts = Int(clamping: n)
            case (4, .varint(let n)): part = Int(clamping: n)
            case (5, .varint(let n)): batch = n
            default: break
            }
        }
        guard !entries.isEmpty, parts >= 1, part < parts else { return nil }
        self.entries = entries
        self.part = part
        self.parts = parts
        self.batch = batch
    }

    private static func entry(_ data: Data) -> Entry? {
        guard let fields = fields(data) else { return nil }
        var secret = Data(), name = "", issuer = "", algorithm: UInt64 = 0, digits: UInt64 = 0, type: UInt64 = 0
        for field in fields {
            switch (field.number, field.value) {
            case (1, .bytes(let raw)): secret = raw
            case (2, .bytes(let raw)): name = String(decoding: raw, as: UTF8.self)
            case (3, .bytes(let raw)): issuer = String(decoding: raw, as: UTF8.self)
            case (4, .varint(let n)): algorithm = n
            case (5, .varint(let n)): digits = n
            case (6, .varint(let n)): type = n
            default: break
            }
        }
        let label = name.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        if issuer.isEmpty, label.count == 2 { issuer = label[0] }
        let account = label.last ?? ""

        let hash: TOTP.Algorithm? = switch algorithm {
        case 0, 1: .sha1
        case 2: .sha256
        case 3: .sha512
        default: nil
        }
        var address: String?
        if type != 1, !secret.isEmpty, let hash {
            var url = URLComponents()
            url.scheme = "otpauth"
            url.host = "totp"
            url.path = "/" + (issuer.isEmpty ? account : issuer + ":" + account)
            url.queryItems = [URLQueryItem(name: "secret", value: TOTP.base32(secret))]
            if !issuer.isEmpty { url.queryItems?.append(URLQueryItem(name: "issuer", value: issuer)) }
            if hash != .sha1 { url.queryItems?.append(URLQueryItem(name: "algorithm", value: hash.rawValue)) }
            if digits == 2 { url.queryItems?.append(URLQueryItem(name: "digits", value: "8")) }
            // Other apps read "+" in a query as a space.
            url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            address = url.string
        }
        return Entry(issuer: issuer.isEmpty ? nil : issuer, account: account, address: address)
    }

    // MARK: Protobuf

    private enum Value { case varint(UInt64), bytes(Data), skipped }

    private static func fields(_ data: Data) -> [(number: UInt64, value: Value)]? {
        let bytes = [UInt8](data)
        var at = 0, out: [(number: UInt64, value: Value)] = []
        func varint() -> UInt64? {
            var value: UInt64 = 0
            for shift in stride(from: UInt64(0), to: 70, by: 7) {
                guard at < bytes.count else { return nil }
                let byte = bytes[at]
                at += 1
                value |= UInt64(byte & 0x7f) << shift
                if byte < 0x80 { return value }
            }
            return nil
        }
        func take(_ count: UInt64) -> Data? {
            guard count <= UInt64(bytes.count - at) else { return nil }
            defer { at += Int(count) }
            return Data(bytes[at..<at + Int(count)])
        }
        while at < bytes.count {
            guard let tag = varint() else { return nil }
            switch tag & 7 {
            case 0:
                guard let n = varint() else { return nil }
                out.append((tag >> 3, .varint(n)))
            case 1:
                guard take(8) != nil else { return nil }
                out.append((tag >> 3, .skipped))
            case 2:
                guard let count = varint(), let raw = take(count) else { return nil }
                out.append((tag >> 3, .bytes(raw)))
            case 5:
                guard take(4) != nil else { return nil }
                out.append((tag >> 3, .skipped))
            default: return nil
            }
        }
        return out
    }
}
