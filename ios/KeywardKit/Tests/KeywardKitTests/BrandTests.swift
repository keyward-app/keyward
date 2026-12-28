import CoreGraphics
import Foundation
import Testing
@testable import KeywardKit

@Test(arguments: [
    ("gitlab.com", "gitlab"), ("about.gitlab.com", "gitlab"), ("GitHub.com.", "github"), ("accounts.google.com", "google"), ("www.amazon.co.uk", "amazon"),
    ("eu-west-1.console.aws.amazon.com", "aws"), ("firebase.google.com", "firebase"), ("account.mi.com", "xiaomi"), ("x.com", "x"), ("medium.com", "medium"), ("manage.auth0.com", "auth0"),
])
func aSiteIsKnownByItsOwnDomain(_ host: String, _ brand: String) { #expect(Brand.site(host)?.name == brand) }

@Test(arguments: ["", "com", ".", "notgitlab.com", "gitlab.com.evil.net", "gitlab.company.com", "gitlab-com.net", "netflix.co", "someone.github.io", "shop.s3.amazonaws.com",
                  "someone.medium.com", "tenant.auth0.com", "xn--gitlb-3ve.com"])
func aLikenessIsNoBrand(_ host: String) { #expect(Brand.site(host) == nil) }

@Test(arguments: [
    ("Gmail", "accounts.google.com", "gmail"), ("Work", "accounts.google.com", "google"), ("Work", "mail.google.com", "gmail"), ("GMAIL old", nil, "gmail"), ("Zoom", nil, "zoom"),
    ("Телеграм код", nil, "telegram"), ("Одноклассники", nil, "odnoklassniki"), ("Wise", nil, "wise"), ("linkedin.cn", "www.linkedin.cn", "linkedin"),
    ("Zoom", "zoom.evil.net", nil), ("Gmail", "gmail.evil.net", nil), ("Zoomer", nil, nil), ("Wise words", nil, nil), ("", nil, nil),
] as [(String, String?, String?)])
func aNameIsAskedOnlyWithoutASite(_ name: String, _ host: String?, _ brand: String?) { #expect(Brand.login(name, at: host)?.name == brand) }

@Test(arguments: [("Edge, Windows", "edge"), ("Yandex Browser, macOS", "yandex"), ("Safari, iPhone", "safari"), ("keyward iOS", "apple"), ("Ubuntu", "ubuntu")])
func aDeviceIsKnownByItsBrowserThenSystem(_ name: String, _ brand: String) { #expect(Brand.device(name)?.name == brand) }

@Test(arguments: ["keyward web", "keyward", "Curiosity"]) func anUnknownDeviceHasNoBrand(_ name: String) { #expect(Brand.device(name) == nil) }

@Test(arguments: CardNetwork.allCases) func everyPaymentSystemHasItsSign(_ network: CardNetwork) { #expect(network.brand != nil) }

@Test func aCardIsKnownByTheNameWrittenDown() {
    #expect(CardNetwork(brand: "Visa Debit") == .visa && CardNetwork(brand: "World MasterCard") == .mastercard && CardNetwork(brand: "Admiral") == nil)
}

/// All icons are of one size: a card and a sign alone go to the edges on their longer side; a disc is a circle under its drawing.
@Test(arguments: Brand.all.filter { $0.look != .disc }) func everySignGoesToTheEdges(_ brand: Brand) {
    let left = brand.layers.map(\.x).min()!, top = brand.layers.map(\.y).min()!
    let right = brand.layers.map { $0.x + $0.width }.max()!, bottom = brand.layers.map { $0.y + $0.height }.max()!
    #expect(abs(max(right - left, bottom - top) - 1) < 0.02)
}

struct SitePictureTests {
    typealias Pixel = SitePicture.Pixel
    static let none = Pixel(r: 0, g: 0, b: 0, a: 0), white = Pixel(r: 255, g: 255, b: 255, a: 255), red = Pixel(r: 230, g: 20, b: 30, a: 255), black = Pixel(r: 0, g: 0, b: 0, a: 255)

    /// `at` gets the place and how far it is from the middle.
    static func picture(_ side: Int = SitePicture.side, _ at: (Int, Int, Double) -> Pixel) -> CGImage {
        let bytes = (0..<side * side).flatMap { i in
            let x = i % side, y = i / side, p = at(x, y, hypot(Double(x) + 0.5 - Double(side) / 2, Double(y) + 0.5 - Double(side) / 2))
            return [p.r, p.g, p.b, p.a]
        }
        return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: CGDataProvider(data: Data(bytes) as CFData)!,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    private func judged(_ at: (Int, Int, Double) -> Pixel) -> SitePicture.Look { SitePicture.judge(SitePicture.Pixels(Self.picture(at: at), SitePicture.side, SitePicture.side)!) }

    private static func picture(at: (Int, Int, Double) -> Pixel) -> CGImage { picture(SitePicture.side, at) }

    @Test func aPictureIsShownByWhatItIs() {
        let none = Self.none, white = Self.white, red = Self.red, black = Self.black
        #expect(judged { _, _, far in far < 5 ? red : none } == .sign)
        #expect(judged { _, _, far in far < 5 ? white : none } == .ink)
        #expect(judged { _, _, far in far < 5 ? black : none } == .ink)
        #expect(judged { _, _, far in far < 2 ? red : far < 5 ? white : none } == .ground(.dark))
        #expect(judged { _, _, far in far < 2 ? red : far < 5 ? black : none } == .ground(.light))
        #expect(judged { _, _, far in far < 8 && far > 4 ? red : none } == .sign)
        #expect(judged { _, _, far in far < 4 ? white : black } == .ground(.colour(0, 0, 0)))
        #expect(judged { _, _, far in far < 8 ? red : none } == .ground(.colour(230, 20, 30)))
        #expect(judged { _, _, far in far < 4 ? red : far < 8 ? white : none } == .ground(.light))
        #expect(judged { x, _, far in far > 8 ? none : x < 8 ? red : black } == .disc)
        #expect(judged { _, _, far in far < 8 && far > 4 ? red : white } == .ground(.light))
        #expect(judged { x, y, _ in (x < 8) == (y < 8) ? red : black } == .disc)
    }

    @Test func theEmptyEdgesAreCutOff() throws {
        let sign = try #require(SitePicture(Self.picture(64) { x, y, _ in (10..<50).contains(x) && (20..<30).contains(y) && x + y != 40 ? Self.red : Self.none }))
        #expect(sign.image.width == 40 && sign.image.height == 10 && sign.share == 1)
        let square = try #require(SitePicture(Self.picture(64) { _, _, far in far < 10 ? Self.white : Self.black }))
        #expect(square.look == .ground(.colour(0, 0, 0)) && square.image.width == 20 && square.image.height == 20)
        #expect(abs(square.share - 0.8 / 2.0.squareRoot()) < 0.001)
        #expect(SitePicture(Self.picture(64) { _, _, _ in Self.none }) != nil, "an empty picture is not a crash")
    }
}

@Test func thePaletteIsThatOfTheWeb() {
    let indigo = Palette.indigo.tones
    #expect([indigo.back.light, indigo.back.dark, indigo.cell.dark].map(\.hex) == [0xEAECEF, 0x0D0E12, 0x1B1D22])
    #expect(indigo.accent.dark.hex == 0xEEB480 && indigo.main.light.hex == 0x051230)
    let mono = Palette.mono.tones
    #expect(mono.mainOn.dark.hex == 0x0B0B0C && mono.accent.dark.hex == 0xF4F4F5 && mono.back.light.hex == 0xECECEC)
}

private func contrast(_ a: Palette.RGB, _ b: Palette.RGB) -> Double {
    func light(_ c: Palette.RGB) -> Double {
        func plain(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * plain(c.red) + 0.7152 * plain(c.green) + 0.0722 * plain(c.blue)
    }
    let (x, y) = (light(a), light(b))
    return (max(x, y) + 0.05) / (min(x, y) + 0.05)
}

@Test(arguments: Palette.allCases) func everyTextIsReadable(_ palette: Palette) {
    let t = palette.tones
    for side in [\Palette.Tone.light, \Palette.Tone.dark] {
        #expect(contrast(t.main[keyPath: side], t.mainOn[keyPath: side]) >= 7)
        #expect(contrast(t.warm[keyPath: side], t.warmOn[keyPath: side]) >= 7)
        #expect(contrast(t.main[keyPath: side], t.mainDim[keyPath: side]) >= 4.5)
        #expect(contrast(t.dim[keyPath: side], t.back[keyPath: side]) >= 4.5)
        #expect(contrast(t.accent[keyPath: side], t.cell[keyPath: side]) >= 4.5)
    }
}
