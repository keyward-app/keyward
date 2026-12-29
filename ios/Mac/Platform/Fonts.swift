import SwiftUI

/// Geist in the sizes of the web client on a wide screen. A Mac has no size of text for the whole system to follow.
extension Font {
    private static func geist(_ size: CGFloat, _ weight: Weight = .regular) -> Font { custom("Geist", fixedSize: size).weight(weight) }
    private static func mono(_ size: CGFloat, _ weight: Weight = .regular) -> Font { custom("Geist Mono", fixedSize: size).weight(weight) }

    static let kwSign = geist(30)
    static let kwTitle = geist(28, .semibold)
    static let kwLarge = geist(25)
    static let kwLead = geist(20)
    static let kwSub = geist(17)
    static let kwHeading = geist(14, .semibold)
    static let kwBody = geist(14)
    static let kwSecond = geist(13)
    static let kwSmall = geist(12)
    static let kwNote = geist(12)
    static let kwTiny = geist(11)
    static let kwMono = mono(14)
    static let kwCode = mono(24, .medium)
    static let kwHeroCode = mono(44, .medium)
    /// The name of a panel.
    static let kwPanel = geist(18, .semibold)
    /// The name of the vault above the sidebar.
    static let kwVault = geist(21, .semibold)
}
