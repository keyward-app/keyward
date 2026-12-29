import SwiftUI

extension ContainerValues { @Entry var isBare = false }

extension View {
    func page() -> some View { modifier(Page()) }

    /// A row without the panel under it.
    func bare() -> some View { containerValue(\.isBare, true) }

    /// What a row can do besides opening: two fingers on the trackpad where the rows are a list of the system, else the menu of a right click.
    func rowActions(edge: HorizontalEdge = .trailing, allowsFullSwipe: Bool = true, @ViewBuilder _ content: () -> some View) -> some View {
        modifier(RowActions(edge: edge, full: allowsFullSwipe, actions: content()))
    }
}

private extension EnvironmentValues { @Entry var swipes = false }

private struct RowActions<Actions: View>: ViewModifier {
    let edge: HorizontalEdge
    let full: Bool
    let actions: Actions
    @Environment(\.swipes) private var swipes

    func body(content: Content) -> some View {
        if swipes { content.swipeActions(edge: edge, allowsFullSwipe: full) { actions } } else { content.contextMenu { actions } }
    }
}

/// The ground of the palette. A sheet lets the system's own ground through.
private struct Page: ViewModifier {
    @Environment(\.isSheet) private var sheet

    func body(content: Content) -> some View {
        content.frame(maxWidth: .infinity, maxHeight: .infinity).background { Theme.back.opacity(sheet ? 0.7 : 1).ignoresSafeArea() }
    }
}

/// The list or the form of a screen: the groups of iOS, one column in the middle of its panel.
struct Panels<Content: View>: View {
    static var width: CGFloat { 604 }

    var form = false
    /// Its rows have `rowActions` and hold no fields to type into: a list of the system swipes, but takes the first click of a field for itself.
    var swipes = false
    @ViewBuilder let content: Content

    var body: some View {
        if swipes { SwipedPanels { content } } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    Group(sections: content) { sections in
                        ForEach(sections) { section in
                            VStack(alignment: .leading, spacing: 6) {
                                if !section.header.isEmpty { section.header.font(.kwSmall).foregroundStyle(Theme.dim).padding(.horizontal, 16) }
                                if section.content.allSatisfy(\.containerValues.isBare) { VStack(spacing: 8) { section.content } }
                                else { Rows { section.content } }
                                if !section.footer.isEmpty { section.footer.font(.kwSmall).foregroundStyle(Theme.dim).padding(.horizontal, 16).fixedSize(horizontal: false, vertical: true) }
                            }
                        }
                    }
                }
                .frame(maxWidth: Self.width).frame(maxWidth: .infinity).padding(.horizontal, 14).padding(.top, 6).padding(.bottom, 20)
            }
            .panelStyles()
        }
    }
}

private extension View {
    func panelStyles() -> some View {
        environment(\.drawsChevrons, true).buttonStyle(RowButton()).toggleStyle(RowToggle()).labeledContentStyle(RowContent()).labelStyle(RowLabel())
    }
}

/// The same look over a list of the system: each row carries its piece of the ground of the group.
private struct SwipedPanels<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        GeometryReader { space in
            let side = max(14, (space.size.width - Panels<Content>.width) / 2)
            List {
                Group(sections: content) { sections in
                    ForEach(sections) { section in
                        if !section.header.isEmpty { plain(section.header, side) }
                        ForEach(section.content) { row in
                            let first = row.id == section.content.first?.id, last = row.id == section.content.last?.id
                            if row.containerValues.isBare { row.frame(maxWidth: .infinity).listRowSeparator(.hidden).listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 4, leading: side - 8, bottom: 4, trailing: side - 8)) }
                            else { row.frame(maxWidth: .infinity, minHeight: 28, alignment: .leading).swipedRow(first: first, last: last, side: side) }
                        }
                        if !section.footer.isEmpty { plain(section.footer, side) }
                        if section.id != sections.last?.id { Color.clear.frame(height: 10).listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(Color.clear) }
                    }
                }
            }
            .swipedList().panelStyles()
        }
    }

    private func plain(_ words: some View, _ side: CGFloat) -> some View {
        words.font(.kwSmall).foregroundStyle(Theme.dim).listRowSeparator(.hidden).listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 5, leading: side + 8, bottom: 5, trailing: side + 8))
    }
}

extension View {
    func swipedList() -> some View {
        listStyle(.plain).scrollContentBackground(.hidden).environment(\.defaultMinListRowHeight, 1).environment(\.swipes, true).focusEffectDisabled()
    }

    /// A row of a system list as a piece of a panel. The table adds eight points of its own on each side.
    func swipedRow(first: Bool, last: Bool, side: CGFloat = 14, chosen: Bool = false, cut: CGFloat = 16) -> some View {
        let r = Theme.card
        return listRowSeparator(.hidden).listRowInsets(EdgeInsets(top: 8, leading: side + 8, bottom: 8, trailing: side + 8)).listRowBackground(
            UnevenRoundedRectangle(topLeadingRadius: first ? r : 0, bottomLeadingRadius: last ? r : 0, bottomTrailingRadius: last ? r : 0, topTrailingRadius: first ? r : 0, style: .continuous)
                .fill(Theme.cell)
                .overlay(alignment: .bottom) { if !last { Line().padding(.leading, cut).padding(.trailing, 16) } }
                .overlay { if chosen { RoundedRectangle(cornerRadius: r - 5, style: .continuous).fill(Theme.fill).padding(5) } }
                .padding(.horizontal, side)
        )
    }
}

/// Between two rows.
struct Line: View {
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View { Rectangle().fill(Theme.text.opacity(contrast == .increased ? 0.4 : 0.09)).frame(height: 1) }
}

/// A group of rows: `cell` on the ground of the window, with the corners of iOS.
struct Rows<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            Group(subviews: content) { rows in
                ForEach(rows) { row in
                    row.frame(maxWidth: .infinity, minHeight: 28, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 8)
                    if row.id != rows.last?.id { Line().padding(.horizontal, 16) }
                }
            }
        }
        // On the whole, not on each row: a style given to a taken-apart view does not reach the button in it.
        .buttonStyle(RowButton()).background(Theme.cell).clipShape(.rect(cornerRadius: Theme.control, style: .continuous))
        .background { RoundedRectangle(cornerRadius: Theme.control, style: .continuous).fill(Theme.cell).panelShadow() }
    }
}

/// A row that is pressed as a whole; the ground reaches the edges of its group.
struct RowButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }

    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        @State private var over = false
        @Environment(\.isEnabled) private var enabled
        @Environment(\.isChosen) private var chosen

        var body: some View {
            configuration.label.foregroundStyle(!enabled ? AnyShapeStyle(Theme.faint) : configuration.role == .destructive ? AnyShapeStyle(Theme.rose) : AnyShapeStyle(.foreground))
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle().inset(by: -8))
                .background {
                    RoundedRectangle(cornerRadius: Theme.row, style: .continuous).fill(Theme.fill).opacity(chosen || configuration.isPressed ? 1 : over && enabled ? 0.6 : 0)
                        .padding(.horizontal, -10).padding(.vertical, -4)
                }
                .animation(.easeOut(duration: 0.12), value: over).onHover { over = $0 }
        }
    }
}

/// The switch stands at the far end of its row and the whole row switches.
private struct RowToggle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.label.frame(maxWidth: .infinity, alignment: .leading)
            Toggle(isOn: configuration.$isOn) { configuration.label }.labelsHidden().toggleStyle(SwitchToggleStyle(tint: Theme.accent)).controlSize(.small)
        }
        .contentShape(.rect).onTapGesture { configuration.isOn.toggle() }
    }
}

/// The signs of the rows stand in one column, quiet as on iOS.
private struct RowLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.icon.foregroundStyle(Theme.dim).frame(width: 22)
            configuration.title
        }
    }
}

private struct RowContent: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.label
            Spacer(minLength: 0)
            configuration.content.foregroundStyle(Theme.dim).multilineTextAlignment(.trailing)
        }
    }
}
