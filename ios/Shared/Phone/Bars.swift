import SwiftUI

/// The bar of a screen by names of our own: on a Mac each panel draws its bar itself, for the window has only one.
/// The title goes before the buttons.
extension View {
    func bar(@ToolbarContentBuilder _ content: () -> some ToolbarContent) -> some View { toolbar(content: content) }
    func bar(@ViewBuilder _ content: () -> some View) -> some View { toolbar(content: content) }
    func barTitle(_ title: Text) -> some View { navigationTitle(title) }
    func barTitle(_ title: LocalizedStringKey) -> some View { navigationTitle(title) }
    @_disfavoredOverload func barTitle(_ title: String) -> some View { navigationTitle(title) }

    /// A title of two lines. A long name is shortened in the middle.
    func barTitle(name: String, note: LocalizedStringKey) -> some View {
        toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    Text(verbatim: name).font(.kwHeading).lineLimit(1).truncationMode(.middle)
                    Text(note).font(.kwTiny).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// What a row can do besides opening. With a mouse these are in the menu of a right click.
    func rowActions(edge: HorizontalEdge = .trailing, allowsFullSwipe: Bool = true, @ViewBuilder _ content: () -> some View) -> some View {
        swipeActions(edge: edge, allowsFullSwipe: allowsFullSwipe, content: content)
    }
}

extension View {
    func counted(_ count: Int) -> some View { badge(count) }
    /// A screen of the stack; on a Mac what the middle column opens stands in the last one.
    func opens<Step: Hashable>(item: Binding<Step?>, @ViewBuilder _ destination: @escaping (Step) -> some View) -> some View { navigationDestination(item: item, destination: destination) }
    func withoutChevron() -> some View { navigationLinkIndicatorVisibility(.hidden) }
    func grows(from id: some Hashable, in space: Namespace.ID) -> some View { navigationTransition(.zoom(sourceID: id, in: space)) }

    /// What rises under a held finger.
    func liftShape(_ shape: some Shape) -> some View { contentShape([.dragPreview, .contextMenuPreview], shape) }
    func alwaysSearchable(_ text: Binding<String>) -> some View { searchable(text: text, placement: .navigationBarDrawer(displayMode: .always)) }
}

/// One of two or three short words.
struct Segments<Value: Hashable, Content: View>: View {
    let title: LocalizedStringKey
    @Binding var selection: Value
    let content: Content

    init(_ title: LocalizedStringKey, selection: Binding<Value>, @ViewBuilder content: () -> Content) {
        (self.title, _selection, self.content) = (title, selection, content())
    }

    var body: some View { Picker(title, selection: $selection) { content }.pickerStyle(.segmented) }
}
