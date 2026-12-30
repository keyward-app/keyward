import SwiftUI

extension View {
    /// A row without the panel under it.
    func bare() -> some View { listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
    func page() -> some View { scrollContentBackground(.hidden).background { Backdrop() } }
}

/// The list or the form of a screen: its groups are panels of the palette.
struct Panels<Content: View>: View {
    var form = false
    /// Of the Mac: a list of the phone always swipes.
    var swipes = false
    @ViewBuilder let content: Content

    var body: some View {
        if form { Form { rows } } else { List { rows } }
    }

    private var rows: some View { Group { content }.listRowBackground(Theme.cell).listRowSeparatorTint(Theme.text.opacity(0.09)).listItemTint(Theme.dim) }
}
