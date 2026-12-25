import Foundation

public struct Server: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// bitwarden.com, bitwarden.eu, a self-hosted Bitwarden or Vaultwarden.
        case bitwarden
        /// keyward-server.
        case keyward
    }

    public let base: URL
    public let kind: Kind

    public static let us = Server(base: URL(string: "https://vault.bitwarden.com")!, kind: .bitwarden)
    public static let eu = Server(base: URL(string: "https://vault.bitwarden.eu")!, kind: .bitwarden)

    init(base: URL, kind: Kind) {
        self.base = base
        self.kind = kind
    }

    /// Accounts saved before keyward-server was known carry no kind.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        base = try c.decode(URL.self, forKey: .base)
        kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .bitwarden
    }

    /// Only https, except loopback, where a test server lives.
    public init(selfHosted text: String) throws {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        if !s.contains("://") { s = "https://" + s }
        guard let url = URL(string: s), let host = url.host(), !host.isEmpty, url.user() == nil, url.query() == nil,
              url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1"].contains(host))
        else { throw APIError.badServerURL }
        base = url
        kind = .bitwarden
    }

    /// Asks an own server what it is, so nobody has to know. Nothing about the
    /// user is sent: only keyward-server refuses this path in its own words.
    func identified() async throws -> Server {
        if self == .us || self == .eu { return self }
        let (status, body) = try await HTTP().send("GET", KeywardAPI.root(self).appending(path: "sync"))
        let code = (try? JSON.parse(body))?["error"]["code"].text
        return Server(base: base, kind: status == 401 && code == "unauthorized" ? .keyward : .bitwarden)
    }
}
