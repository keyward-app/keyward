import SwiftUI

/// The bar of a screen by names of our own: on a Mac each panel draws its bar itself, for the window has only one.
/// The title goes before the buttons.
extension View {
    func bar(@ToolbarContentBuilder _ content: () -> some ToolbarContent) -> some View { toolbar(content: content) }
    func bar(@ViewBuilder _ content: () -> some View) -> some View { toolbar(content: content) }
    func barTitle(_ title: Text) -> some View { navigationTitle(title) }
    func barTitle(_ title: LocalizedStringKey) -> some View { navigationTitle(title) }
    @_disfavoredOverload func barTitle(_ title: String) -> some View { navigationTitle(title) }

    /// One of two or three short words.
    func segments() -> some View { pickerStyle(.segmented) }

    /// What a row can do besides opening. With a mouse these are in the menu of a right click.
    func rowActions(edge: HorizontalEdge = .trailing, allowsFullSwipe: Bool = true, @ViewBuilder _ content: () -> some View) -> some View {
        swipeActions(edge: edge, allowsFullSwipe: allowsFullSwipe, content: content)
    }
}
