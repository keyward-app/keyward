import SwiftUI

/// Held by a view whose only observed object is its own `@State`. It does nothing here: the build for macOS 13 has another one
/// (`ios/Kit13/App/Observed.swift`), and without it would not draw such a view again.
struct Watching: DynamicProperty {}
