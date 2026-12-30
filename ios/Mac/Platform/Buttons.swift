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
        if !on { self } else if #available(macOS 26, *), !Demo.isHidden { glassEffect(.regular, in: shape) } else { background(.ultraThinMaterial, in: shape) }
    }

    /// The system's own glass button, as on iOS: `Shared/Phone/Glass`.
    func glassButton(prominent: Bool = false, destructive: Bool = false, circle: Bool = false) -> some View {
        buttonStyle(GlassButton(prominent: prominent, destructive: destructive, circle: circle))
    }

    /// What every window and sheet begins with. The system would draw a ring around what has the focus.
    func brand() -> some View { dressed().repainted() }

    /// Without `repainted`, for what keeps its place when another palette is chosen.
    func dressed() -> some View {
        font(.kwBody).foregroundStyle(Theme.text).buttonStyle(Quiet()).textFieldStyle(.plain).focusEffectDisabled().paletteTint()
    }
}

/// A style and not a modifier: `disabled` may be said on the button itself, where only its style hears it.
private struct GlassButton: PrimitiveButtonStyle {
    let prominent, destructive, circle: Bool

    func makeBody(configuration: Configuration) -> some View { Face(style: self, configuration: configuration) }

    private struct Face: View {
        let style: GlassButton
        let configuration: PrimitiveButtonStyleConfiguration
        @Environment(\.isEnabled) private var enabled
        @Environment(\.appearsActive) private var active

        var body: some View {
            Group {
                // Glass that cannot be pressed is only a smudge with a shadow.
                if style.prominent, !enabled { Button(configuration).buttonStyle(Dead()) }
                else if #available(macOS 26, *), !Demo.isHidden {
                    if style.prominent { words.buttonStyle(.glassProminent) } else { Button(configuration).buttonStyle(.glass) }
                } else {
                    if style.prominent { words.buttonStyle(BorderedProminentButtonStyle()) } else { Button(configuration).buttonStyle(BorderedButtonStyle()) }
                }
            }
            .buttonBorderShape(style.circle ? .circle : .capsule)
            .tint(style.prominent ? (style.destructive ? Theme.danger : Theme.main) : nil)
        }

        /// The system takes the colour from under the words while another window is in front: white ones would be lost on bare glass.
        private var words: some View { Button(configuration).foregroundStyle(!active ? Theme.text : style.destructive ? .white : Theme.mainOn) }
    }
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
