import Foundation

/// The second steps that happen on a page of the server: a security key or passkey, and Duo.
/// The page answers by opening an address that starts with `scheme`.
public struct TwoFactorPages: Sendable {
    /// Written into the pages of every Bitwarden server; they answer to no other.
    public static let scheme = "bitwarden"
    public static let duo = 2, organizationDuo = 6, securityKey = 7

    let vault: URL
    /// What the server said about each method, by its number.
    let answers: JSON

    /// Nil when the server gave nothing to open.
    public func page(for provider: Int, title: String, button: String, back: String) throws -> URL? {
        let answer = answers[String(provider)]
        if provider != Self.securityKey {
            guard let url = answer["authUrl"].text.flatMap(URL.init(string:)) else { return nil }
            guard Self.isDuo(url) else { throw APIError.unreadable }
            return url
        }
        guard answer["challenge"].text != nil else { return nil }
        let callback = Self.scheme + "://webauthn-callback"
        let request = JSON.object([
            "data": .string(String(decoding: try answer.data(), as: UTF8.self)), "callbackUri": .string(callback), "mobile": .bool(true),
            "headerText": .string(title), "btnText": .string(button), "btnReturnText": .string(back),
        ])
        // The page reads a bare "+" as a space.
        let safe = CharacterSet.alphanumerics
        func escaped(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: safe)! }
        var parts = URLComponents(url: vault.appending(path: "webauthn-mobile-connector.html"), resolvingAgainstBaseURL: false)!
        parts.percentEncodedQuery = "data=\(escaped(try request.data().base64EncodedString()))&parent=\(escaped(callback))&v=2"
        return parts.url
    }

    /// A server that was broken into must not send the user to a look-alike page.
    private static func isDuo(_ url: URL) -> Bool {
        guard url.scheme == "https", url.user() == nil, url.port == nil || url.port == 443, url.path() == "/oauth/v1/authorize",
              let host = url.host() else { return false }
        return host.wholeMatch(of: /api-[a-zA-Z0-9]+\.(duosecurity|duofederal)\.com/) != nil
    }

    /// What goes to the server in place of a typed code.
    public static func token(from callback: URL, provider: Int) throws -> String {
        let query = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { query.first { $0.name == name }?.value.flatMap { $0.isEmpty ? nil : $0 } }
        if provider == securityKey {
            if let token = value("data") { return token }
        } else if let code = value("code"), let state = value("state") { return code + "|" + state }
        throw value("error").map(APIError.refused) ?? APIError.unreadable
    }
}
