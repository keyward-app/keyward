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

    init(_ name: String, _ look: Look, _ layers: [Layer], ink: Paint = .paper, share: Double = 1, domains: String = "") {
        (self.name, self.look, self.layers, self.ink, self.share, self.domains) = (name, look, layers, ink, share, domains)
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

    public var brand: Brand? { kind == .card ? cardNetwork?.brand : siteHost.flatMap(Brand.site) }
}
