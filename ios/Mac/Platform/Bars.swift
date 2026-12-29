import SwiftUI

/// A window has one toolbar and three panels, so each panel draws a bar of its own. The shared screens say `barTitle` and then
/// `bar`; the names of SwiftUI's toolbar are taken here by plain views, so that their items land in it.
enum PanelBar { static let height: CGFloat = 60 }

enum ToolbarItemPlacement { case automatic, cancellationAction, confirmationAction, primaryAction, principal, topBarLeading, topBarTrailing, bottomBar, keyboard, destructiveAction }
typealias ToolbarContent = View
typealias ToolbarContentBuilder = ViewBuilder

struct ToolbarItem<Content: View>: View {
    var placement = ToolbarItemPlacement.automatic
    @ViewBuilder let content: Content

    var body: some View {
        if placement == .confirmationAction { content.buttonStyle(Pill(prominent: true)) } else { content }
    }
}

struct ToolbarItemGroup<Content: View>: View {
    var placement = ToolbarItemPlacement.automatic
    @ViewBuilder let content: Content

    var body: some View { content }
}

struct ToolbarSpacer: View {
    var body: some View { Spacer().frame(width: 4) }
}

extension View {
    func bar(@ViewBuilder _ content: () -> some View) -> some View {
        let items = content()
        return overlay(alignment: .topTrailing) {
            HStack(spacing: 6) { items }.buttonStyle(Pill()).menuStyle(.button).menuIndicator(.hidden).fixedSize().frame(height: PanelBar.height).padding(.trailing, 16)
        }
    }

    func barTitle(_ title: Text) -> some View { modifier(BarTitle(title: title)) }
    func barTitle(_ title: LocalizedStringKey) -> some View { barTitle(Text(title)) }
    @_disfavoredOverload func barTitle(_ title: String) -> some View { barTitle(Text(verbatim: title)) }

    func rowActions(edge _: HorizontalEdge = .trailing, allowsFullSwipe _: Bool = true, @ViewBuilder _ content: () -> some View) -> some View { contextMenu { content() } }
}

private struct BarTitle: ViewModifier {
    let title: Text
    @Environment(\.isPresented) private var presented
    @Environment(\.isPushed) private var pushed
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content.navigationBarBackButtonHidden().safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: 8) {
                if presented, pushed {
                    Button { dismiss() } label: { Image("chevron.left") }.buttonStyle(Pill()).accessibilityLabel(Text("Back")).keyboardShortcut("[")
                }
                title.font(.kwPanel).lineLimit(1).truncationMode(.middle).accessibilityAddTraits(.isHeader).padding(.leading, presented && pushed ? 2 : 6)
                Spacer(minLength: 0)
            }
            // The buttons of the bar lie over its other end.
            .padding(.leading, 16).padding(.trailing, 110).frame(height: PanelBar.height).background(Theme.panel)
        }
    }
}

extension EnvironmentValues {
    /// In a stack, where a presented screen has somewhere to go back to; a sheet is closed by its own button.
    @Entry var isPushed = false
}

/// The stack of the system with the bar of ours.
struct NavigationStack<Root: View>: View {
    private var path: Binding<NavigationPath>?
    private let root: Root
    @State private var own = NavigationPath()

    init(@ViewBuilder root: () -> Root) { self.root = root() }

    init<Step: Hashable>(path: Binding<[Step]>, @ViewBuilder root: () -> Root) {
        self.root = root()
        self.path = Binding {
            path.wrappedValue.reduce(into: NavigationPath()) { $0.append($1) }
        } set: { now in
            // Only ways back come from here: a step forward is made by the owner of the path.
            path.wrappedValue.removeLast(max(path.wrappedValue.count - now.count, 0))
        }
    }

    var body: some View {
        SwiftUI.NavigationStack(path: path ?? $own) { root.environment(\.isPushed, false) }
            .environment(\.isPushed, true)
            // A sheet takes the size of what is in it, and a scroll view has none.
            .frame(minWidth: 380, idealWidth: 560, minHeight: 320, idealHeight: 620)
    }
}

extension View {
    /// A field on the panel: the search of the system goes to the toolbar of the window, which has none.
    func searchable(text: Binding<String>, prompt: LocalizedStringKey = "Search") -> some View {
        safeAreaInset(edge: .top, spacing: 0) {
            SearchField(text: text, prompt: prompt).frame(maxWidth: 604).padding(.horizontal, 14).padding(.bottom, 8).frame(maxWidth: .infinity).background(Theme.panel)
        }
    }

    func alwaysSearchable(_ text: Binding<String>) -> some View { searchable(text: text) }
}

struct SearchField: View {
    @Binding var text: String
    var prompt: LocalizedStringKey = "Name, login or site"
    /// Grows with every call for the field.
    var calls = 0
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(decorative: "magnifyingglass").foregroundStyle(Theme.dim)
            TextField("Search", text: $text, prompt: Text(prompt).foregroundStyle(Theme.dim)).focused($focused)
                .onExitCommand { if text.isEmpty { focused = false } else { text = "" } }
            if !text.isEmpty {
                Button { text = "" } label: { Image("xmark.circle.fill").foregroundStyle(Theme.dim) }.buttonStyle(.plain).accessibilityLabel(Text("Clear"))
            }
        }
        .padding(.horizontal, 14).frame(height: 40).background(focused ? Theme.over : Theme.group, in: .capsule)
        .contentShape(.capsule).onTapGesture { focused = true }.onChange(of: calls) { focused = true }
    }
}
