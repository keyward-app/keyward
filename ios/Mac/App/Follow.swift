import KeywardDesk
import Observation
import SwiftUI

/// Calls `changed` at once and after every change of what `value` reads. For what has to go on while no window is open.
@MainActor func follow<Value>(_ value: @escaping @MainActor () -> Value, _ changed: @escaping @MainActor (Value) -> Void) {
    let now = withObservationTracking(value) { Task { @MainActor in follow(value, changed) } }
    changed(now)
}

extension Words {
    /// Follows the language of the view it is drawn in.
    var text: Text {
        var key = LocalizedStringKey.StringInterpolation(literalCapacity: 0, interpolationCount: 0)
        for (at, part) in self.key.components(separatedBy: "%@").enumerated() {
            if at > 0 { key.appendInterpolation(args.indices.contains(at - 1) ? args[at - 1] : "") }
            key.appendLiteral(part)
        }
        return Text(LocalizedStringKey(stringInterpolation: key))
    }

    /// For AppKit and VoiceOver.
    var said: String {
        let language = Language.current, words = language.bundle.localizedString(forKey: key, value: key, table: nil)
        return args.isEmpty ? words : String(format: words, locale: language.locale, arguments: args)
    }
}
