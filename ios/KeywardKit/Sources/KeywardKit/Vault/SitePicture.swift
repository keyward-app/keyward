import CoreGraphics

/// A downloaded picture of a site without its empty edges, and how it is shown: all icons are of one size.
public struct SitePicture: @unchecked Sendable {
    public enum Look: Equatable, Sendable {
        /// A sign alone, one of a single black or white ink, what may be cut to a circle, or a sign on a circle.
        case sign, ink, disc, ground(Ground)
    }

    public enum Ground: Equatable, Sendable {
        case light, dark, colour(UInt8, UInt8, UInt8)
    }

    public let image: CGImage
    public let look: Look

    /// The part of the icon it takes: a sign on a circle is as large as the drawn ones are on theirs.
    public var share: Double {
        guard case .ground = look else { return 1 }
        let ratio = Double(image.height) / Double(image.width)
        return min(0.62, 0.8 / hypot(1, min(ratio, 1 / ratio)))
    }

    /// The side the picture is made smaller to before it is judged.
    static let side = 16
    /// Enough for the largest icon of the app.
    private static let largest = 256

    public init?(_ source: CGImage) {
        let scale = min(1, Double(Self.largest) / Double(max(source.width, source.height)))
        let width = max(1, Int(Double(source.width) * scale)), height = max(1, Int(Double(source.height) * scale))
        guard let whole = Pixels(source, width, height) else { return nil }
        var box = whole.bounds { whole[$0].a > 40 } ?? CGRect(x: 0, y: 0, width: width, height: height)
        guard let cut = whole.image.cropping(to: box), let small = Pixels(cut, Self.side, Self.side) else { return nil }
        look = Self.judge(small)
        if case .ground = look {
            // On a ground of its own, what is not of its colour. A disc has it in the middle of the upper edge, and its soft rim is not the sign.
            let x = Int(box.minX), y = Int(box.minY), w = Int(box.width), h = Int(box.height)
            let square = whole[y * width + x].a > 200
            let own = whole[(square ? y : y + Int((Double(h) / 12).rounded())) * width + (square ? x : x + w / 2)]
            func inside(_ i: Int) -> Bool {
                square || hypot((Double(i % width - x) + 0.5) / Double(w) - 0.5, (Double(i / width - y) + 0.5) / Double(h) - 0.5) < 0.45
            }
            if own.a > 200 { box = whole.bounds { whole[$0].a > 40 && inside($0) && whole[$0].distance(own) > 30 } ?? box }
        }
        guard let image = whole.image.cropping(to: box) else { return nil }
        self.image = image
    }

    struct Pixel: Equatable {
        var r, g, b, a: UInt8
        func distance(_ other: Pixel) -> Double {
            let red = Double(r) - Double(other.r), green = Double(g) - Double(other.g), blue = Double(b) - Double(other.b)
            return (red * red + green * green + blue * blue).squareRoot()
        }
        var isLight: Bool { min(r, g, b) > 215 }
        var brightness: Double { Double(r) * 0.21 + Double(g) * 0.72 + Double(b) * 0.07 }
    }

    struct Pixels {
        let width: Int
        let all: [Pixel]
        let image: CGImage

        subscript(_ i: Int) -> Pixel { all[i] }

        /// Whole and in the middle, as it is shown.
        init?(_ source: CGImage, _ width: Int, _ height: Int) {
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.interpolationQuality = .high
            let scale = min(Double(width) / Double(source.width), Double(height) / Double(source.height))
            let w = Double(source.width) * scale, h = Double(source.height) * scale
            context.draw(source, in: CGRect(x: (Double(width) - w) / 2, y: (Double(height) - h) / 2, width: w, height: h))
            guard let image = context.makeImage(), let data = context.data else { return nil }
            let bytes = data.assumingMemoryBound(to: UInt8.self)
            self.width = width
            self.image = image
            all = (0..<width * height).map { i in
                let a = bytes[i * 4 + 3]
                func plain(_ at: Int) -> UInt8 { a == 0 ? 0 : UInt8(min(255, Int(bytes[i * 4 + at]) * 255 / Int(a))) }
                return Pixel(r: plain(0), g: plain(1), b: plain(2), a: a)
            }
        }

        /// The box of the pixels that are something; nil if there are none.
        func bounds(_ something: (Int) -> Bool) -> CGRect? {
            var left = Int.max, top = Int.max, right = -1, bottom = -1
            for i in all.indices where something(i) {
                let x = i % width, y = i / width
                (left, right, top, bottom) = (min(left, x), max(right, x), min(top, y), max(bottom, y))
            }
            return right < 0 ? nil : CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
        }
    }

    /// By `side` by `side` pixels, without empty edges.
    static func judge(_ pixels: Pixels) -> Look {
        let middle = Double(side) / 2
        let all = pixels.all.enumerated().map { i, pixel in (pixel: pixel, far: hypot(Double(i % side) + 0.5 - middle, Double(i / side) + 0.5 - middle)) }
        // A letter or a ring has holes in the circle, a plate has none.
        if all.contains(where: { $0.far < 7 && $0.pixel.a < 200 }) {
            let seen = all.map(\.pixel).filter { $0.a > 100 }
            func part(_ fits: (Pixel) -> Bool) -> Double { Double(seen.count(where: fits)) / Double(max(1, seen.count)) }
            let light = part(\.isLight)
            if light == 1 || part({ max($0.r, $0.g, $0.b) < 70 }) == 1 { return .ink }
            if light > 0.7 { return .ground(.dark) }
            return part { $0.brightness < 55 } > 0.25 ? .ground(.light) : .sign
        }
        let corners = [0, side - 1, side * (side - 1), side * side - 1].map { all[$0].pixel }, rim = all.filter { $0.far > 6 && $0.far < 7 }.map(\.pixel)
        func even(_ part: [Pixel]) -> Bool { part.allSatisfy { $0.a > 200 && $0.distance(part[0]) < 30 } }
        guard let edge = even(corners) ? corners : even(rim) ? rim : nil else {
            // A large sign on a white disc comes close to its rim.
            return Double(rim.count(where: \.isLight)) / Double(rim.count) > 0.6 ? .ground(.light) : .disc
        }
        return .ground(edge.allSatisfy { min($0.r, $0.g, $0.b) > 240 } ? .light : .colour(edge[0].r, edge[0].g, edge[0].b))
    }
}
