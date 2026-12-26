import CryptoKit
import KeywardKit
import SwiftUI

struct SiteLogo: Sendable {
    let image: UIImage
    /// Drawn to its corners: fills the tile instead of sitting on a white one.
    let solid: Bool
    /// The logo's own colour, for the surfaces around it; nil when it is black and white.
    let tint: Color?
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
        return [0, side - 1, side * (side - 1), side * side - 1].allSatisfy { pixels[$0] > 200 }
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
            if let logo = logo ?? domain.flatMap({ SiteIcons.ready[$0] }) {
                Image(uiImage: logo.image).resizable().scaledToFit().frame(width: side(logo), height: side(logo))
                    .frame(width: size, height: size).background(.white).clipShape(.rect(cornerRadius: size * 0.24)).tileShadow(!flat)
                    .accessibilityHidden(true)
            } else if item.kind == .login { Monogram(name: item.label.title, size: size, flat: flat) }
            else { Monogram(name: item.name, icon: item.kind.icon, size: size, fill: item.kind.color, flat: flat) }
        }
        .task(id: domain) {
            logo = nil
            guard let domain, let vault = model.vault else { return }
            logo = await SiteIcons.shared.logo(domain: domain, vault: vault)
            if let logo { tint?.wrappedValue = logo.tint ?? .gray }
        }
    }
}
