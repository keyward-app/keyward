import Foundation

/// How a saved address is compared with the open page; the numbers are Bitwarden's.
public enum SiteRule: Int, CaseIterable, Sendable {
    /// Bitwarden widens it to the whole registered domain; here it stays with the host and the names under it.
    case domain = 0
    case host, startsWith, exact, regularExpression, never
}

public struct SavedSite: Equatable, Sendable, ExpressibleByStringLiteral {
    public var text: String
    /// A number, not `SiteRule`: a rule this app does not know goes back unchanged.
    public var match: Int?

    public init(_ text: String, match: Int? = nil) {
        self.text = text
        self.match = match
    }

    public init(stringLiteral text: String) { self.init(text) }

    public var rule: SiteRule? {
        get { match.flatMap(SiteRule.init) }
        set { match = newValue?.rawValue }
    }

    /// iOS compares by domain only, so an address with a narrower rule is not handed to it.
    public var isForSystem: Bool { match == nil || rule == .domain }

    public func matches(_ site: String) -> Bool {
        guard match != nil else { return SiteMatch.matches(saved: text, site: site) }
        return switch rule {
        case .domain: SiteMatch.matches(saved: text, site: site)
        case .host: SiteMatch.sameHost(saved: text, site: site)
        case .startsWith: !text.isEmpty && site.hasPrefix(text)
        case .exact: site == text
        case .regularExpression:
            (try? NSRegularExpression(pattern: text, options: .caseInsensitive))?
                .firstMatch(in: site, range: NSRange(site.startIndex..., in: site)) != nil
        case .never, nil: false
        }
    }
}

public enum SiteMatch {
    public static func host(_ text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text.contains("://") ? text : "https://" + text), ["http", "https"].contains(url.scheme?.lowercased()),
              var host = url.host()?.lowercased() else { return nil }
        while host.hasSuffix(".") { host.removeLast() }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host.isEmpty ? nil : host
    }

    static func sameHost(saved: String, site: String) -> Bool {
        guard matches(saved: saved, site: site), let host = host(saved), host == self.host(site) else { return false }
        func port(_ text: String) -> Int? { URL(string: text.contains("://") ? text : "https://" + text)?.port }
        // An app names a bare domain, with no port to compare.
        return !site.contains("://") || port(saved) == port(site)
    }

    /// The saved host itself or a name under it, never the other way round: an
    /// item for `accounts.example.com` is not offered to all of `example.com`.
    public static func matches(saved: String, site: String) -> Bool {
        // On plain http anyone on the network can put up the form.
        if saved.lowercased().hasPrefix("https://"), site.lowercased().hasPrefix("http://") { return false }
        guard let saved = host(saved), let site = host(site) else { return false }
        return site == saved || (saved.contains(".") && site.hasSuffix("." + saved))
    }
}

extension Item {
    public func belongs(to sites: [String]) -> Bool {
        self.sites.contains { saved in sites.contains(where: saved.matches) }
    }
}
