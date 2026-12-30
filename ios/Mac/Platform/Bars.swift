import AppKit
import SwiftUI

/// In the window a screen has the toolbar, the title and the search of the system. A sheet of a Mac has none of the three: the system
/// puts the buttons at its bottom and drops the title and the search, so there the bar is ours. The names of SwiftUI's toolbar
/// are taken here by plain views, so that the shared screens say their buttons once for both.
enum SheetBar {
    static let height: CGFloat = 60
    /// As wide as the column under it, with its margins.
    static let width: CGFloat = 632
}

extension EnvironmentValues {
    @Entry var isSheet = false
    /// In the stack of a sheet, where a presented screen has somewhere to go back to; the sheet itself is closed by its own button.
    @Entry var isPushed = false
    /// The search asked for around a title of a sheet: the title draws it under itself.
    @Entry var barSearch: BarSearch?
}

enum ToolbarItemPlacement { case automatic, cancellationAction, confirmationAction, primaryAction, principal, topBarLeading, topBarTrailing, bottomBar, keyboard, destructiveAction }
typealias ToolbarContent = View
typealias ToolbarContentBuilder = ViewBuilder

struct ToolbarItem<Content: View>: View {
    var placement = ToolbarItemPlacement.automatic
    @ViewBuilder let content: Content
    @Environment(\.isSheet) private var sheet

    var body: some View {
        if sheet { content.glassButton(prominent: placement == .confirmationAction) } else { content }
    }
}

struct ToolbarItemGroup<Content: View>: View {
    var placement = ToolbarItemPlacement.automatic
    @ViewBuilder let content: Content

    var body: some View { content }
}

extension View {
    func bar(@ViewBuilder _ content: () -> some View) -> some View { modifier(Bar(items: content())) }

    /// The way back stands before the title and apart from what is done on the screen. Only for the window.
    func backBar(_ shown: Bool, shortcut: KeyboardShortcut, _ back: @escaping () -> Void) -> some View {
        toolbar {
            if shown {
                SwiftUI.ToolbarItem(placement: .navigation) {
                    Button(action: back) { Image("chevron.left") }.help(Text("Back")).accessibilityLabel(Text("Back")).keyboardShortcut(shortcut)
                }
            }
        }
    }

    /// Over a screen that does not scroll the system draws a band of its own grey, which is of no palette.
    @ViewBuilder func withoutBand(_ on: Bool = true) -> some View { toolbarBackgroundVisibility(on ? .hidden : .automatic, for: .windowToolbar) }

    func barTitle(_ title: Text) -> some View { modifier(BarTitle(title: title)) }
    func barTitle(_ title: LocalizedStringKey) -> some View { barTitle(Text(title)) }
    @_disfavoredOverload func barTitle(_ title: String) -> some View { barTitle(Text(verbatim: title)) }
    /// A title of two lines. A long name is shortened in the middle.
    func barTitle(name: String, note: LocalizedStringKey) -> some View { modifier(BarTitle(title: Text(verbatim: name), note: Text(note))) }

    /// Said after `barTitle`, whose bar shows the field in a sheet.
    func searchable(text: Binding<String>, prompt: LocalizedStringKey = "Search") -> some View { modifier(Searching(text: text, prompt: prompt)) }

    /// Here every search field is always in sight. Said after `barTitle`, as the other one.
    func alwaysSearchable(_ text: Binding<String>) -> some View { searchable(text: text) }
}

private extension View {
    /// What scrolls under it fades by the system's own effect.
    @ViewBuilder func topBar(@ViewBuilder _ bar: () -> some View) -> some View {
        if #available(macOS 26, *) { safeAreaBar(edge: .top, spacing: 0, content: bar) } else {
            let bar = bar()
            safeAreaInset(edge: .top, spacing: 0) { bar.background(.bar) }
        }
    }
}

private struct Bar<Items: View>: ViewModifier {
    let items: Items
    @Environment(\.isSheet) private var sheet

    func body(content: Content) -> some View {
        if sheet {
            content.overlay(alignment: .topTrailing) {
                HStack(spacing: 8) { items }.controlSize(.large).menuIndicator(.hidden).fixedSize().frame(height: SheetBar.height).padding(.trailing, 16)
                    .frame(maxWidth: SheetBar.width, alignment: .trailing).frame(maxWidth: .infinity)
            }
        } else {
            content.toolbar { SwiftUI.ToolbarItemGroup(placement: .primaryAction) { items.menuIndicator(.hidden) } }
        }
    }
}

private struct BarTitle: ViewModifier {
    let title: Text
    var note: Text?
    @Environment(\.isSheet) private var sheet
    @Environment(\.isPresented) private var presented
    @Environment(\.isPushed) private var pushed
    @Environment(\.dismiss) private var dismiss
    @Environment(\.barSearch) private var search

    func body(content: Content) -> some View {
        if sheet {
            content.environment(\.barSearch, nil).navigationBarBackButtonHidden().topBar {
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        if presented, pushed {
                            Button { dismiss() } label: { Image("chevron.left") }.glassButton(circle: true).controlSize(.large).accessibilityLabel(Text("Back")).keyboardShortcut("[")
                        }
                        VStack(alignment: .leading, spacing: 0) {
                            title.font(.kwSub.weight(.semibold)).accessibilityAddTraits(.isHeader)
                            note?.font(.kwSmall).foregroundStyle(.secondary)
                        }
                        .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                    }
                    // The buttons of the bar lie over its other end.
                    .padding(.leading, 20).padding(.trailing, 150).frame(height: SheetBar.height)
                    if let search { SearchField(text: search.text, prompt: search.prompt).padding(.horizontal, 14).padding(.bottom, 10) }
                }
                .frame(maxWidth: SheetBar.width).frame(maxWidth: .infinity)
            }
        } else { content.navigationTitle(title) }
    }
}

struct BarSearch {
    let text: Binding<String>
    let prompt: LocalizedStringKey
}

private struct Searching: ViewModifier {
    @Binding var text: String
    let prompt: LocalizedStringKey
    @Environment(\.isSheet) private var sheet
    @Environment(Desk.self) private var desk: Desk?
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        if sheet { content.environment(\.barSearch, BarSearch(text: $text, prompt: prompt)) } else {
            content.searchable(text: $text, placement: .toolbar, prompt: Text(prompt)).searchFocused($focused).onChange(of: desk?.finds) { focused = true }
        }
    }
}

/// The search field of the toolbar is AppKit's and draws a ring around itself in the colour of the system.
@MainActor enum Ringless {
    static func watch() {
        NotificationCenter.default.addObserver(forName: NSToolbar.willAddItemNotification, object: nil, queue: .main) { note in
            guard let item = note.userInfo?["item"] as? NSSearchToolbarItem else { return }
            MainActor.assumeIsolated { item.searchField.focusRingType = .none }
        }
    }
}

/// The stack of a sheet. The window has the system's: `SwiftUI.NavigationStack`.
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
        SwiftUI.NavigationStack(path: path ?? $own) { root.environment(\.isPushed, false).environment(\.barSearch, nil) }
            .environment(\.isPushed, true).environment(\.isSheet, true).environment(\.opensBeside, false)
            // A sheet takes the size of what is in it, and a scroll view has none.
            .frame(minWidth: 380, idealWidth: 560, minHeight: 320, idealHeight: 620)
            // Styles do not come into a sheet from the window under it.
            .brand()
    }
}

struct SearchField: View {
    @Binding var text: String
    var prompt: LocalizedStringKey = "Name, login or site"
    /// Ready for typing as soon as it is there.
    var takesFocus = false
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
        .padding(.horizontal, 12).frame(height: 34).background(focused ? Theme.text.opacity(0.12) : Theme.fill, in: .capsule)
        .contentShape(.capsule).onTapGesture { focused = true }.onAppear { if takesFocus { focused = true } }
    }
}
