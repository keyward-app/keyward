import KeywardKit
import SwiftUI

extension Color {
    init(_ tone: Palette.Tone) {
        let (light, dark) = (UIColor(tone.light), UIColor(tone.dark))
        self.init(UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }
}

private extension UIColor {
    convenience init(_ c: Palette.RGB) { self.init(red: c.red, green: c.green, blue: c.blue, alpha: 1) }
}
