import Foundation

/// The colours of the app by the user's choice: six values, every other one is derived as in the web's tokens.css.
public enum Palette: String, CaseIterable, Identifiable, Sendable {
    case mono, graphite, green, sea, blue, indigo, plum, wine

    public var id: Self { self }

    public struct RGB: Equatable, Sendable {
        public let red, green, blue: Double

        public init(_ hex: UInt32) {
            (red, green, blue) = (Double(hex >> 16 & 255) / 255, Double(hex >> 8 & 255) / 255, Double(hex & 255) / 255)
        }

        /// Red, green and blue of a lightness, a chroma and a hue in degrees.
        init(oklch l: Double, _ c: Double, _ h: Double) { self.init(oklab: l, c * cos(h * .pi / 180), c * sin(h * .pi / 180)) }

        private init(oklab l: Double, _ a: Double, _ b: Double) {
            func cube(_ v: Double) -> Double { v * v * v }
            let long = cube(l + 0.3963377774 * a + 0.2158037573 * b), middle = cube(l - 0.1055613458 * a - 0.0638541728 * b), short = cube(l - 0.0894841775 * a - 1.2914855480 * b)
            func seen(_ v: Double) -> Double { min(1, max(0, v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055)) }
            red = seen(4.0767416621 * long - 3.3077115913 * middle + 0.2309699292 * short)
            green = seen(-1.2684380046 * long + 2.6097574011 * middle - 0.3413193965 * short)
            blue = seen(-0.0041960863 * long - 0.7034186147 * middle + 1.7076147010 * short)
        }

        private var oklab: (l: Double, a: Double, b: Double) {
            func plain(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            let r = plain(red), g = plain(green), b = plain(blue)
            let long = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b), middle = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
            let short = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
            return (0.2104542553 * long + 0.7936177850 * middle - 0.0040720468 * short, 1.9779984951 * long - 2.4285922050 * middle + 0.4505937099 * short,
                    0.0259040371 * long + 0.7827717662 * middle - 0.8086757660 * short)
        }

        func mixed(with other: RGB, _ part: Double) -> RGB {
            let a = oklab, b = other.oklab
            return RGB(oklab: a.l + (b.l - a.l) * part, a.a + (b.a - a.a) * part, a.b + (b.b - a.b) * part)
        }

        public var hex: UInt32 { [red, green, blue].reduce(0) { $0 << 8 | UInt32(($1 * 255).rounded()) } }
    }

    public struct Tone: Equatable, Sendable {
        public let light, dark: RGB

        public init(light: RGB, dark: RGB) { (self.light, self.dark) = (light, dark) }
    }

    public struct Tones: Sendable {
        /// The ground, a panel on it.
        public let back, cell: Tone
        /// A group on a panel of a wide screen.
        public let group: Tone
        /// Under a downloaded sign that is dark.
        public let tile: Tone
        public let text, dim, faint: Tone
        /// The main card, the primary button, what is selected; the text on it, quieter text on it, a second button on it.
        public let main, mainOn, mainDim, mainInner: Tone
        /// Danger on the main card.
        public let mainRose: Tone
        /// The one most frequent action of a screen.
        public let warm, warmOn: Tone
        /// Small signs on a panel, and what stands on their colour.
        public let accent, accentOn: Tone
        /// The one warm piece of the mark: a palette without a hue has a grey one.
        public let secret: Tone
        public let digit, symbol: Tone
    }

    /// Main, main in the dark, accent and the text on it by theme, hue and chroma of the neutrals; the last three are of the palettes that turn over in the dark.
    private var values: (main: UInt32, night: UInt32, warm: (UInt32, UInt32), warmOn: (UInt32, UInt32), hue: Double, chroma: Double, on: UInt32?, sign: UInt32?, signOn: UInt32?) {
        switch self {
        case .mono: (0x0B0B0C, 0xF4F4F5, (0xFFFFFF, 0x0B0B0C), (0x0B0B0C, 0xFFFFFF), 265, 0, 0x0B0B0C, 0xF4F4F5, 0x0B0B0C)
        case .graphite: (0x3C3D40, 0xC6C7CA, (0xF1F1F2, 0x232326), (0x1C1C1E, 0xF4F4F5), 265, 0, 0x161618, 0xD6D7DA, 0x161618)
        case .green: (0x004F46, 0x005A4F, (0xFDBF68, 0xFDBF68), (0x2A1C04, 0x2A1C04), 178, 0.006, nil, nil, nil)
        case .sea: (0x064F6E, 0x0A5A7C, (0xF99D1B, 0xF99D1B), (0x2A1800, 0x2A1800), 232, 0.007, nil, nil, nil)
        case .blue: (0x1C4286, 0x25509C, (0xEBD3A2, 0xEBD3A2), (0x2A2110, 0x2A2110), 262, 0.007, nil, nil, nil)
        case .indigo: (0x051230, 0x1D2F66, (0xEEB480, 0xEEB480), (0x2B1808, 0x2B1808), 266, 0.005, nil, nil, nil)
        case .plum: (0x501345, 0x651B58, (0xFDBF68, 0xFDBF68), (0x2A1C04, 0x2A1C04), 335, 0.006, nil, nil, nil)
        case .wine: (0x802626, 0x862A2A, (0xEEB480, 0xEEB480), (0x2B1408, 0x2B1408), 40, 0.007, nil, nil, nil)
        }
    }

    public var tones: Tones {
        let v = values, tinted = v.chroma > 0 ? 1.0 : 0
        func tone(_ light: RGB, _ dark: RGB) -> Tone { Tone(light: light, dark: dark) }
        func grey(_ light: (Double, Double), _ dark: (Double, Double)) -> Tone { tone(RGB(oklch: light.0, light.1, v.hue), RGB(oklch: dark.0, dark.1, v.hue)) }
        let main = tone(RGB(v.main), RGB(v.night)), white = RGB(0xFFFFFF), mainOn = tone(white, v.on.map { RGB($0) } ?? white)
        func onMain(_ part: Double) -> Tone { tone(main.light.mixed(with: mainOn.light, part), main.dark.mixed(with: mainOn.dark, part)) }
        return Tones(
            back: grey((0.942, v.chroma), (0.165, v.chroma * 1.6)), cell: tone(white, RGB(oklch: 0.232, v.chroma * 2, v.hue)),
            group: grey((0.962, v.chroma), (0.285, v.chroma * 2.2)),
            tile: tone(white.mixed(with: RGB(oklch: 0.21, 0.025 * tinted, v.hue), 0.05), white),
            text: grey((0.21, 0.025 * tinted), (0.96, 0.006 * tinted)), dim: grey((0.51, 0.02 * tinted), (0.7, 0.018 * tinted)), faint: grey((0.77, 0.012 * tinted), (0.45, 0.014 * tinted)),
            main: main, mainOn: mainOn, mainDim: onMain(0.76), mainInner: onMain(0.12),
            mainRose: tone(mainOn.light.mixed(with: RGB(0xFF3D62), 0.45), mainOn.dark.mixed(with: RGB(0xFF3D62), 0.45)),
            warm: tone(RGB(v.warm.0), RGB(v.warm.1)), warmOn: tone(RGB(v.warmOn.0), RGB(v.warmOn.1)),
            accent: tone(main.light, RGB(v.sign ?? v.warm.1)), accentOn: tone(white, RGB(v.signOn ?? v.warmOn.1)),
            secret: v.chroma > 0 ? tone(RGB(v.warm.0), RGB(v.warm.1)) : tone(RGB(0x94959B), RGB(0x94959B)),
            digit: grey((0.5, 0.11), (0.82, 0.08)), symbol: tone(RGB(0xB3541E), RGB(0xEEB480)))
    }
}
