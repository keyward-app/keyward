import SwiftUI

/// The text of the screens by its part in them. `Mac/Platform/Fonts` has the same names in sizes for a mouse.
extension Font {
    static let kwSign = Font.largeTitle
    static let kwTitle = Font.largeTitle.weight(.bold)
    static let kwLarge = Font.title
    static let kwLead = Font.title2
    static let kwSub = Font.title3
    static let kwHeading = Font.headline
    static let kwBody = Font.body
    static let kwSecond = Font.subheadline
    static let kwSmall = Font.footnote
    static let kwNote = Font.caption
    static let kwTiny = Font.caption2
    static let kwMono = Font.body.monospaced()
    static let kwCode = Font.system(.title, design: .monospaced).weight(.medium)
    static let kwHeroCode = Font.system(.largeTitle, design: .monospaced).weight(.medium)
}
