import CryptoKit
import KeywardKit
import SwiftUI

struct SiteLogo: Sendable {
    let image: UIImage
    /// Drawn to its corners: fills the tile instead of sitting on a white one.
    let solid: Bool
    /// The logo's own colour, for the surfaces around it; nil when it is black and white.
    let tint: Color?
    /// Set when the logo is the payment system's own, so that it is not repeated in the corner.
    var network: CardNetwork?
}

/// Site logos from the vault server. Kept in memory only: a cache on disk would
/// list the user's sites in the clear.
actor SiteIcons {
    static let shared = SiteIcons()

    /// What has been loaded, for a view that is drawn once and cannot wait: the picture under a dragging finger.
    @MainActor private(set) static var ready: [String: SiteLogo] = [:]

    private var loading: [String: Task<SiteLogo?, Never>] = [:]
    private var blank: Task<SHA256Digest?, Never>?

    func logo(domain: String, vault: Vault) async -> SiteLogo? {
        if let task = loading[domain] { return await task.value }
        // An unknown site gets a grey globe with status 200: learn what it looks like.
        let blank = blank ?? Task {
            await Self.fetch("keyward-no-such-site-7f3a.com", vault).map { SHA256.hash(data: $0) }
        }
        self.blank = blank
        let task = Task { () -> SiteLogo? in
            guard let data = await Self.fetch(domain, vault), await blank.value != SHA256.hash(data: data), let image = UIImage(data: data) else { return nil }
            return SiteLogo(image: image, solid: Self.hasSolidCorners(image), tint: Self.tint(image))
        }
        loading[domain] = task
        let logo = await task.value
        if loading[domain] == task { await MainActor.run { Self.ready[domain] = logo } }
        return logo
    }

    /// The bank's logo for a card, kept under the item: the card may change, and then `changed` does too.
    func logo(card: Item, vault: Vault) async -> SiteLogo? {
        let name = Self.name(card)
        if let task = loading[name] { return await task.value }
        let task = Task { () -> SiteLogo? in
            guard let bank = try? await vault.bank(of: card), let data = try? await vault.icon(of: bank), let image = UIImage(data: data) else { return nil }
            return SiteLogo(image: image, solid: true, tint: Self.tint(image), network: bank.network)
        }
        loading[name] = task
        let logo = await task.value
        if loading[name] == task { await MainActor.run { Self.ready[name] = logo } }
        return logo
    }

    static func name(_ card: Item) -> String { "card \(card.id) \(card.changed)" }

    func forget() async {
        loading = [:]
        blank = nil
        await MainActor.run { Self.ready = [:] }
    }

    private static func hasSolidCorners(_ image: UIImage) -> Bool {
        let side = 16
        var pixels = [UInt8](repeating: 0, count: side * side)
        guard let source = image.cgImage, source.width == source.height,
              let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return false }
        context.draw(source, in: CGRect(x: 0, y: 0, width: side, height: side))
        // One step in from the corner: a logo with rounded corners of its own is cut by the tile's rounder ones anyway.
        let near = 1, far = side - 2
        return [(near, near), (far, near), (near, far), (far, far)].allSatisfy { pixels[$0.1 * side + $0.0] > 200 }
    }

    /// The average of the pixels, weighted by how colourful they are.
    private static func tint(_ image: UIImage) -> Color? {
        let side = 24
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let source = image.cgImage,
              let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(source, in: CGRect(x: 0, y: 0, width: side, height: side))
        var sum = (0.0, 0.0, 0.0), total = 0.0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let (r, g, b) = (Double(pixels[i]), Double(pixels[i + 1]), Double(pixels[i + 2]))
            let weight = max(r, g, b) - min(r, g, b)
            sum = (sum.0 + r * weight, sum.1 + g * weight, sum.2 + b * weight)
            total += weight
        }
        guard total > Double(side * side) * 8 else { return nil }
        return Color(red: sum.0 / total / 255, green: sum.1 / total / 255, blue: sum.2 / total / 255)
    }

    private static func fetch(_ domain: String, _ vault: Vault) async -> Data? {
        guard let data = try? await vault.icon(domain: domain), data.count < 512 * 1024 else { return nil }
        return data
    }
}

struct ItemIcon: View {
    let item: Item
    var size: CGFloat = 40
    var flat = false
    var tint: Binding<Color?>?
    @Environment(AppModel.self) private var model
    @AppStorage("icons", store: Shared.defaults) private var icons = true
    @State private var logo: SiteLogo?
    @State private var network: CardNetwork?

    private var key: String? { item.kind == .card ? SiteIcons.name(item) : domain }

    private var domain: String? {
        guard icons, item.kind == .login, let uri = item.uris.first,
              let host = URL(string: uri.contains("://") ? uri : "https://" + uri), ["http", "https"].contains(host.scheme),
              let name = host.host(), name.contains(".") else { return nil }
        return name
    }

    /// A tiny favicon stays small and sharp instead of being blown up.
    private func side(_ logo: SiteLogo) -> CGFloat {
        let pixels = CGFloat(logo.image.cgImage?.width ?? 0)
        if logo.solid, pixels >= size * 1.5 { return size }
        return min(size * 0.64, max(size * 0.42, pixels / 2))
    }

    var body: some View {
        Group {
            if let logo = logo ?? key.flatMap({ SiteIcons.ready[$0] }) {
                Image(uiImage: logo.image).resizable().scaledToFit().frame(width: side(logo), height: side(logo))
                    .frame(width: size, height: size).background(.white).clipShape(.rect(cornerRadius: size * 0.24)).iconGlass(corner: size * 0.24)
                    .overlay(alignment: .bottomTrailing) { if let network, network != logo.network, size >= 40 { NetworkMark(network: network, size: size) } }
                    .tileShadow(!flat).accessibilityHidden(true)
            } else if let network { NetworkTile(network: network, size: size).tileShadow(!flat) } else if item.kind == .login { Monogram(name: item.label.title, size: size, flat: flat) }
            else { Monogram(name: item.name, icon: item.kind.icon, size: size, fill: item.kind.color, flat: flat) }
        }
        .task(id: key) {
            logo = nil
            network = item.cardNetwork
            guard let vault = model.vault else { return }
            if item.kind == .card { logo = await SiteIcons.shared.logo(card: item, vault: vault) }
            else if let domain { logo = await SiteIcons.shared.logo(domain: domain, vault: vault) }
            if let logo { tint?.wrappedValue = logo.tint ?? .gray }
        }
    }
}

/// The payment system alone, for a card whose bank is not known.
private struct NetworkTile: View {
    let network: CardNetwork
    let size: CGFloat

    var body: some View {
        let full = network == .amex
        Image("Network-\(network.rawValue)").resizable().scaledToFit().padding(full ? 0 : size * 0.13)
            .frame(width: size, height: size).background(.white).clipShape(.rect(cornerRadius: size * 0.24)).iconGlass(corner: size * 0.24)
            .accessibilityHidden(true)
    }
}

/// The payment system in the corner of the bank's logo.
private struct NetworkMark: View {
    let network: CardNetwork
    let size: CGFloat

    var body: some View {
        Image("Network-\(network.rawValue)").resizable().scaledToFit().padding(size * 0.035)
            .frame(width: size * 0.4, height: size * 0.25).background(.white, in: .rect(cornerRadius: size * 0.07)).padding(size * 0.06)
    }
}
