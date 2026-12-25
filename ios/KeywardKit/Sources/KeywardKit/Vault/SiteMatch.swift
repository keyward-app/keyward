import Foundation

public enum SiteMatch {
    public static func host(_ text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text.contains("://") ? text : "https://" + text), ["http", "https"].contains(url.scheme?.lowercased()),
              var host = url.host()?.lowercased() else { return nil }
        while host.hasSuffix(".") { host.removeLast() }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host.isEmpty ? nil : host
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
        uris.contains { uri in sites.contains { SiteMatch.matches(saved: uri, site: $0) } }
    }
}
