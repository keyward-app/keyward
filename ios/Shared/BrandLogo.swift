import KeywardKit
import SwiftUI

/// The sign of a brand in its colours. All are of one size: a circle, a card and a sign alone go to the edges.
struct BrandLogo: View {
    let brand: Brand
    var size: CGFloat = 40

    var body: some View {
        ZStack(alignment: .topLeading) {
            // The sign is cut through a disc or a card, and its colour is seen from under it.
            switch brand.look {
            case .disc: under(Circle(), 0.76, 0.76)
            case .card: under(RoundedRectangle(cornerRadius: size * brand.share * 0.08), 0.86, 0.66)
            case .sign: EmptyView()
            }
            ForEach(brand.layers, id: \.symbol) { layer in
                Image(decorative: layer.symbol).resizable().foregroundStyle(Color(layer.paint))
                    .frame(width: size * layer.width, height: size * layer.height).offset(x: size * layer.x, y: size * layer.y)
            }
        }
        .frame(width: size, height: size, alignment: .topLeading)
        .background { if brand.look == .disc { Circle().fill(Color(brand.layers[0].paint)) } }
        .clipShape(brand.look == .disc ? AnyShape(Circle()) : AnyShape(Rectangle()))
        .accessibilityHidden(true)
    }

    private func under(_ shape: some Shape, _ width: CGFloat, _ height: CGFloat) -> some View {
        shape.fill(Color(brand.ink)).frame(width: size * brand.share * width, height: size * brand.share * height).frame(width: size, height: size)
    }
}

private extension Color {
    @MainActor init(_ paint: Brand.Paint) {
        self = switch paint {
        case .rgb(let hex): Color(light: hex, dark: hex)
        case .text: Theme.text
        case .paper: Color(light: 0xFFFFFF, dark: 0x121212)
        case .plate: Color(light: 0x1C1C1E, dark: 0x000000)
        }
    }
}
