import SwiftUI

/// The roles of `Shared/Phone/Fonts`: the system font with the same weights and proportions, in sizes for a mouse.
/// A Mac has no size of text for the whole system to follow.
extension Font {
    static let kwSign = Font.system(size: 28)
    static let kwTitle = Font.system(size: 28, weight: .bold)
    static let kwLarge = Font.system(size: 23)
    static let kwLead = Font.system(size: 18)
    static let kwSub = Font.system(size: 16)
    static let kwHeading = Font.system(size: 14, weight: .semibold)
    static let kwBody = Font.system(size: 14)
    static let kwSecond = Font.system(size: 12.5)
    static let kwSmall = Font.system(size: 11.5)
    static let kwNote = Font.system(size: 11)
    static let kwTiny = Font.system(size: 10.5)
    static let kwMono = Font.system(size: 14, design: .monospaced)
    static let kwCode = Font.system(size: 23, weight: .medium, design: .monospaced)
    static let kwHeroCode = Font.system(size: 30, weight: .medium, design: .monospaced)
}
