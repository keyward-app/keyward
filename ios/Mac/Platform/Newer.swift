import SwiftUI

// What the build for macOS 13 (ios/project.mac13.yml) leaves out, for want of the names in it. Its own is in Kit13/App.

extension ContainerValues { @Entry var isBare = false }

extension View {
    /// A row without the panel under it.
    func bare() -> some View { containerValue(\.isBare, true) }

    /// Another palette is seen by itself: every view that read a colour is drawn again.
    func repainted() -> some View { self }
}
