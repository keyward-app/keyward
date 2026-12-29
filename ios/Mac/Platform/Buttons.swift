import SwiftUI

/// Words that can be pressed: a ground shows only under the pointer.
struct Quiet: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }

    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        @State private var over = false
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            configuration.label.foregroundStyle(!enabled ? AnyShapeStyle(Theme.faint) : configuration.role == .destructive ? AnyShapeStyle(Theme.rose) : AnyShapeStyle(.foreground))
                .padding(.horizontal, 10).padding(.vertical, 5).background(over && enabled ? Theme.fill : .clear, in: .capsule).contentShape(.capsule)
                .opacity(configuration.isPressed ? 0.7 : 1).onHover { over = $0 }
        }
    }
}

extension View {
    /// The ground of a row or a control under the pointer.
    func hovers(in shape: some Shape = .rect(cornerRadius: Theme.row, style: .continuous), on: Bool = true) -> some View { modifier(Hover(shape: shape, on: on)) }

    @ViewBuilder func glassPlate(in shape: some Shape, on: Bool = true) -> some View {
        if !on { self } else if #available(macOS 26, *) { glassEffect(.regular, in: shape) } else { background(.ultraThinMaterial, in: shape) }
    }

    /// The system's own glass button, as on iOS: `Shared/Phone/Glass`.
    func glassButton(prominent: Bool = false, destructive: Bool = false, circle: Bool = false) -> some View {
        modifier(GlassButton(prominent: prominent, destructive: destructive, circle: circle))
    }

    /// What every window and sheet begins with. The system would draw a ring around what has the focus.
    func brand() -> some View {
        font(.kwBody).foregroundStyle(Theme.text).buttonStyle(Quiet()).textFieldStyle(.plain).focusEffectDisabled().paletteTint()
    }
}

private struct GlassButton: ViewModifier {
    let prominent, destructive, circle: Bool
    @Environment(\.isEnabled) private var enabled

    func body(content: Content) -> some View {
        Group {
            // Glass that cannot be pressed is only a smudge with a shadow.
            if prominent, !enabled { content.buttonStyle(Dead()) }
            else if #available(macOS 26, *) {
                if prominent { words(content.buttonStyle(.glassProminent)) } else { content.buttonStyle(.glass) }
            } else {
                if prominent { words(content.buttonStyle(.borderedProminent)) } else { content.buttonStyle(.bordered) }
            }
        }
        .buttonBorderShape(circle ? .circle : .capsule)
        .tint(prominent ? (destructive ? Theme.danger : Theme.main) : nil)
    }

    private func words(_ button: some View) -> some View { button.foregroundStyle(destructive ? .white : Theme.mainOn) }
}

/// The system greys a prominent button that is off in a colour of its own.
private struct Dead: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.foregroundStyle(Theme.faint).padding(.horizontal, 12).padding(.vertical, 5).background(Theme.fill, in: .capsule)
    }
}

private struct Hover<S: Shape>: ViewModifier {
    let shape: S
    let on: Bool
    @State private var over = false

    func body(content: Content) -> some View {
        content.background(over && on ? Theme.fill : .clear, in: shape).onHover { over = $0 }.animation(.easeOut(duration: 0.12), value: over)
    }
}

extension Theme {
    static let row: CGFloat = 14
}
