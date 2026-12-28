import Foundation

/// A known site, payment system or browser: its sign, colours and own domains. The table is in BrandTable.swift.
public struct Brand: Equatable, Sendable {
    public enum Look: Equatable, Sendable { case disc, card, sign }

    public enum Paint: Equatable, Sendable {
        case rgb(UInt32)
        /// Black brands: light in the dark theme.
        case text
        /// The sign on `text`.
        case paper
        /// Black in the dark theme too, else it is lost in the panel.
        case plate
    }

    /// One colour of the sign: a symbol and its frame, in shares of the icon.
    public struct Layer: Equatable, Sendable {
        public let symbol: String
        public let paint: Paint
        public let x, y, width, height: Double

        init(_ symbol: String, _ paint: Paint, _ x: Double, _ y: Double, _ width: Double, _ height: Double) {
            (self.symbol, self.paint, self.x, self.y, self.width, self.height) = (symbol, paint, x, y, width, height)
        }
    }

    public let name: String
    public let look: Look
    public let layers: [Layer]
    /// Seen through the sign, which is cut out of a disc or a card.
    public let ink: Paint
    /// How large the drawing is on the icon: a disc goes over the edges, so that its sign is as large as the others.
    public let share: Double
    let domains: String
    let names: String

    init(_ name: String, _ look: Look, _ layers: [Layer], ink: Paint = .paper, share: Double = 1, domains: String = "", names: String = "") {
        (self.name, self.look, self.layers, self.ink, self.share, self.domains, self.names) = (name, look, layers, ink, share, domains, names)
    }

    private static let byName = Dictionary(uniqueKeysWithValues: all.map { ($0.name, $0) })

    /// The own domains of a brand, with all under them; `=` is without: strangers have pages there, and the sign would vouch for them.
    private static let byDomain = Dictionary(uniqueKeysWithValues: all.flatMap { brand in brand.domains.split(separator: " ").map { (String($0), brand) } })

    public static func named(_ name: String) -> Brand? { byName[name] }

    /// The brand of a host: its domain or one under it, never a likeness. The nearest wins.
    public static func site(_ host: String) -> Brand? {
        var host = host.lowercased()
        if host.hasSuffix(".") { host.removeLast() }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        if let exact = byDomain["=" + host] { return exact }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        return parts.indices.lazy.compactMap { byDomain[parts[$0...].joined(separator: ".")] }.first
    }

    /// How an item is called when no site is written in it: the first words of its name; `=` is the whole name, for what is a word too.
    private static let called = all.flatMap { brand in brand.names.split(separator: "|").map { (String($0), brand) } }

    static func called(_ name: String) -> Brand? {
        let said = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return called.first { one, _ in
            if one.hasPrefix("=") { return said == one.dropFirst() }
            guard said.hasPrefix(one) else { return false }
            return !(said.dropFirst(one.count).first.map { $0.isLetter || $0.isNumber } ?? false)
        }?.1
    }

    /// The brand of a login. A site alone says whose it is: a name beside a foreign site would vouch for it, so the name is asked
    /// only where there is no site, and to tell the mail from the rest of Google.
    static func login(_ name: String, at host: String?) -> Brand? {
        guard let host else { return called(name) }
        let site = site(host)
        guard site?.name == "google", let mail = called(name), mail.name == "gmail" else { return site }
        return mail
    }

    private static let devices: [(sign: String, name: String)] = [
        ("edge", "edge"), ("opera", "opera"), ("yandex", "yandex"), ("firefox", "firefox"), ("brave", "brave"), ("chrome", "chrome"), ("safari", "safari"),
        ("iphone", "apple"), ("ipad", "apple"), ("ios", "apple"), ("mac", "apple"), ("android", "android"), ("windows", "windows"), ("ubuntu", "ubuntu"), ("linux", "linux"),
    ]

    /// The browser of a session, else its system.
    public static func device(_ name: String) -> Brand? {
        let name = name.lowercased(), words = name.split { !$0.isLetter }
        return devices.first { $0.sign == "ios" ? words.contains("ios") : name.contains($0.sign) }.flatMap { named($0.name) }
    }
}

extension CardNetwork {
    public var brand: Brand? { Brand.named(rawValue) }
}

extension Item {
    /// The host of the first address, when it is a site.
    public var siteHost: String? {
        guard kind == .login, let uri = uris.first, let url = URL(string: uri.contains("://") ? uri : "https://" + uri),
              ["http", "https"].contains(url.scheme), let host = url.host(), host.contains(".") else { return nil }
        return host
    }

    public var brand: Brand? { 
        switch kind {
        case .card: cardNetwork?.brand
        case .login: Brand.login(name, at: siteHost)
        default: nil
        }
    }
}
