import SwiftUI

extension EnvironmentValues {
    /// The middle column of the window: what is opened there stands in the last one.
    @Entry var opensBeside = false
    /// A list of iOS draws a chevron at the end of a link by itself.
    @Entry var drawsChevrons = false
    /// The row whose screen is open beside.
    @Entry var isChosen = false
}

/// The link of the shared screens. The system's one is used everywhere but in the middle column, where it would need a selection of the list.
struct NavigationLink<Title: View, Destination: View>: View {
    private let title: Title
    private let destination: Destination?
    private let byValue: ((AnyView) -> AnyView)?
    @State private var id = UUID()
    @Environment(\.opensBeside) private var beside
    @Environment(\.drawsChevrons) private var chevron
    @Environment(Desk.self) private var desk: Desk?

    init(@ViewBuilder destination: () -> Destination, @ViewBuilder label: () -> Title) {
        (title, self.destination, byValue) = (label(), destination(), nil)
    }

    var body: some View {
        if let byValue { byValue(AnyView(row)) }
        else if beside, let desk, let destination {
            let chosen = desk.beside?.id == id
            Button { desk.show(destination, id) } label: { row }.environment(\.isChosen, chosen).accessibilityAddTraits(chosen ? .isSelected : [])
        } else { SwiftUI.NavigationLink { destination } label: { row } }
    }

    @ViewBuilder private var row: some View {
        if chevron {
            HStack(spacing: 8) {
                title.frame(maxWidth: .infinity, alignment: .leading)
                Image(decorative: "chevron.right").font(.kwSmall.weight(.semibold)).foregroundStyle(Theme.faint)
            }
        } else { title }
    }
}

extension NavigationLink where Destination == EmptyView {
    init(value: some Hashable, @ViewBuilder label: () -> Title) {
        (title, destination, byValue) = (label(), nil, { title in AnyView(SwiftUI.NavigationLink(value: value) { title }) })
    }
}

extension NavigationLink where Destination == EmptyView, Title == Text {
    init(_ title: LocalizedStringKey, value: some Hashable) { self.init(value: value) { Text(title) } }
    @_disfavoredOverload init(_ title: String, value: some Hashable) { self.init(value: value) { Text(verbatim: title) } }
}

extension View {
    func withoutChevron() -> some View { environment(\.drawsChevrons, false) }

    func opens<Step: Hashable>(item: Binding<Step?>, @ViewBuilder _ destination: @escaping (Step) -> some View) -> some View {
        modifier(ItemDestination(item: item, destination: destination))
    }

    /// Outside a list of the system a badge is not drawn.
    func counted(_ count: Int) -> some View {
        HStack(spacing: 8) {
            self
            Spacer(minLength: 0)
            if count > 0 { Text(count, format: .number).foregroundStyle(Theme.dim).monospacedDigit() }
        }
    }
}

private struct ItemDestination<Step: Hashable, Screen: View>: ViewModifier {
    @Binding var item: Step?
    let destination: (Step) -> Screen
    @Environment(\.opensBeside) private var beside
    @Environment(Desk.self) private var desk: Desk?

    func body(content: Content) -> some View {
        if beside, let desk {
            content.onChange(of: item) { _, step in
                guard let step else { return }
                desk.show(destination(step), UUID())
                item = nil
            }
        } else {
            content.navigationDestination(isPresented: Binding { item != nil } set: { if !$0 { item = nil } }) { if let item { destination(item) } }
        }
    }
}
