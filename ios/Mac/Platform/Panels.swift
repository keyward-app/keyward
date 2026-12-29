import SwiftUI

extension View {
    func page() -> some View { modifier(Page()) }
}

extension EnvironmentValues {
    /// Straight on the ground of the window, with no panel around: before the vault is open.
    @Entry var isOnGround = false
}

private struct Page: ViewModifier {
    @Environment(\.isOnGround) private var ground

    func body(content: Content) -> some View { content.frame(maxWidth: .infinity, maxHeight: .infinity).background(ground ? .clear : Theme.panel) }
}

/// The list or the form of a screen, one column in the middle of its panel. Drawn by hand: a list of the system brings its own
/// corners, its own selection and the ring of the focus.
struct Panels<Content: View>: View {
    static var width: CGFloat { 604 }

    var form = false
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                Group(sections: content) { sections in
                    ForEach(sections) { section in
                        VStack(alignment: .leading, spacing: 6) {
                            if !section.header.isEmpty { section.header.font(.kwSmall).foregroundStyle(Theme.dim).padding(.horizontal, 18) }
                            if !section.content.isEmpty { Rows { section.content } }
                            if !section.footer.isEmpty { section.footer.font(.kwSmall).foregroundStyle(Theme.dim).padding(.horizontal, 18).fixedSize(horizontal: false, vertical: true) }
                        }
                    }
                }
            }
            .frame(maxWidth: Self.width).frame(maxWidth: .infinity).padding(.horizontal, 14).padding(.top, 4).padding(.bottom, 20)
        }
        .buttonStyle(RowButton()).toggleStyle(RowToggle()).labeledContentStyle(RowContent())
    }
}

/// A group on a panel: a tinted ground, and lines that are cuts to the panel.
struct Rows<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            Group(subviews: content) { rows in
                ForEach(rows) { row in
                    row.frame(maxWidth: .infinity, minHeight: 28, alignment: .leading).padding(.horizontal, 18).padding(.vertical, 8)
                    if row.id != rows.last?.id { Rectangle().fill(Theme.panel).frame(height: 1).padding(.leading, 18) }
                }
            }
        }
        // On the whole, not on each row: a style given to a taken-apart view does not reach the button in it.
        .buttonStyle(RowButton()).background(Theme.group).clipShape(.rect(cornerRadius: Theme.control, style: .continuous))
    }
}

/// A row that is pressed as a whole; the ground reaches the edges of its group.
struct RowButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }

    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        @State private var over = false
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            configuration.label.foregroundStyle(!enabled ? AnyShapeStyle(Theme.faint) : configuration.role == .destructive ? AnyShapeStyle(Theme.rose) : AnyShapeStyle(.foreground))
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle().inset(by: -8))
                .background { if over, enabled { Rectangle().fill(Theme.fill).padding(.horizontal, -18).padding(.vertical, -20) } }
                .onHover { over = $0 }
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

private struct RowContent: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.label
            Spacer(minLength: 0)
            configuration.content.foregroundStyle(Theme.dim).multilineTextAlignment(.trailing)
        }
    }
}
