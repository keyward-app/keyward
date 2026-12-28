import CryptoKit
import KeywardKit
import SwiftUI

struct SiteLogo: Sendable {
    let picture: SitePicture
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
            guard let data = await Self.fetch(domain, vault), await blank.value != SHA256.hash(data: data), let picture = Self.picture(data) else { return nil }
            return SiteLogo(picture: picture)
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
            guard let bank = try? await vault.bank(of: card), let data = try? await vault.icon(of: bank), let picture = Self.picture(data) else { return nil }
            return SiteLogo(picture: picture, network: bank.network)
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

    private static func picture(_ data: Data) -> SitePicture? { UIImage(data: data)?.cgImage.flatMap(SitePicture.init) }

    private static func fetch(_ domain: String, _ vault: Vault) async -> Data? {
        guard let data = try? await vault.icon(domain: domain), data.count < 512 * 1024 else { return nil }
        return data
    }
}

/// Of one size with the drawn logos: a sign alone goes to the edges, one on a circle is as large as it is on theirs.
private struct SitePictureView: View {
    let picture: SitePicture
    let size: CGFloat

    var body: some View {
        let side = size * picture.share, image = Image(decorative: picture.image, scale: 1).interpolation(.high).resizable()
        Group {
            switch picture.look {
            case .sign: image.scaledToFit()
            case .ink: image.renderingMode(.template).scaledToFit().foregroundStyle(Theme.text)
            case .disc: image.scaledToFill().frame(width: side, height: side).clipShape(.circle)
            // White of the picture takes the colour of the circle.
            case .ground(let ground): image.scaledToFit().blendMode(ground == .light ? .multiply : .normal)
            }
        }
        .frame(width: side, height: side).frame(width: size, height: size)
        .background { if case .ground(let ground) = picture.look { Circle().fill(colour(ground)) } }
        .compositingGroup()
    }

    private func colour(_ ground: SitePicture.Ground) -> Color {
        switch ground {
        case .light: Theme.tile
        case .dark: Color(light: 0x16181A, dark: 0x3A3D42)
        case .colour(let r, let g, let b): Color(red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255)
        }
    }
}

struct ItemIcon: View {
    let item: Item
    var size: CGFloat = 40
    @Environment(AppModel.self) private var model
    @AppStorage("icons", store: Shared.defaults) private var icons = true
    @State private var logo: SiteLogo?
    @State private var brand: Brand?

    private var key: String? { item.kind == .card ? SiteIcons.name(item) : domain }

    /// The server is not asked about a site whose logo is here.
    private var domain: String? { icons && item.brand == nil ? item.siteHost : nil }

    var body: some View {
        let known = item.kind == .card ? brand : item.brand
        Group {
            if let logo = logo ?? key.flatMap({ SiteIcons.ready[$0] }) {
                SitePictureView(picture: logo.picture, size: size)
                    .overlay(alignment: .bottomTrailing) { if let brand, size >= 40, brand != logo.network?.brand { BrandLogo(brand: brand, size: size * 0.42) } }
            } else if let known { BrandLogo(brand: known, size: size) }
            else { Monogram(name: item.label.title, icon: item.kind == .login ? nil : item.kind.icon, size: size) }
        }
        .accessibilityHidden(true)
        .task(id: key) {
            logo = nil
            guard let vault = model.vault else { return }
            if item.kind == .card {
                // Its number is opened for this: not on every drawing.
                brand = item.brand
                logo = await SiteIcons.shared.logo(card: item, vault: vault)
            } else if let domain { logo = await SiteIcons.shared.logo(domain: domain, vault: vault) }
        }
    }
}
