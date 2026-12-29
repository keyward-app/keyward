import AppKit
import KeywardKit
import SwiftUI

extension Color {
    init(_ tone: Palette.Tone) {
        let (light, dark) = (NSColor(tone.light), NSColor(tone.dark))
        self.init(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light })
    }
}

private extension NSColor {
    convenience init(_ c: Palette.RGB) { self.init(srgbRed: c.red, green: c.green, blue: c.blue, alpha: 1) }
}
