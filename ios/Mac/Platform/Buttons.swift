import SwiftUI

/// A capsule, and a circle when it holds a sign alone. The pointer and the press are answered with the ground.
struct Pill: ButtonStyle {
    var prominent = false
    var destructive = false
    var large = false

    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, style: self) }

    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        let style: Pill
        @State private var over = false
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var still

        var body: some View {
            let side: CGFloat = style.large ? 40 : 34, danger = style.destructive || configuration.role == .destructive
            configuration.label.font(.kwBody.weight(.medium)).lineLimit(1)
                .foregroundStyle(!enabled ? Theme.faint : style.prominent ? (danger ? .white : Theme.mainOn) : danger ? Theme.rose : Theme.text)
                .padding(.horizontal, 9).frame(minWidth: side, minHeight: side)
                .background(ground(danger), in: .capsule).contentShape(.capsule)
                .scaleEffect(configuration.isPressed && !still ? 0.96 : 1).animation(.easeOut(duration: 0.12), value: configuration.isPressed)
                .onHover { over = $0 }
        }

        private func ground(_ danger: Bool) -> Color {
            if style.prominent { return !enabled ? Theme.fill : (danger ? Theme.danger : Theme.main).mix(with: Theme.mainOn, by: over ? 0.12 : 0) }
            return over && enabled ? Theme.over : Theme.fill
        }
    }
}

/// Words that can be pressed: a ground shows only under the pointer.
struct Quiet: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }

    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        @State private var over = false
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            configuration.label.foregroundStyle(!enabled ? AnyShapeStyle(Theme.faint) : configuration.role == .destructive ? AnyShapeStyle(Theme.rose) : AnyShapeStyle(.foreground))
                .padding(.horizontal, 10).padding(.vertical, 5).background(over && enabled ? Theme.fill : .clear, in: .capsule).contentShape(.rect)
                .opacity(1).onHover { over = $0 }
        }
    }
}

extension View {
    /// The ground of a row or a control under the pointer.
    func hovers(in shape: some Shape = .rect(cornerRadius: Theme.row, style: .continuous), on: Bool = true) -> some View { modifier(Hover(shape: shape, on: on)) }

    /// No glass on a Mac: the brand has none.
    func glassPlate(in shape: some Shape, on: Bool = true) -> some View { background(on ? AnyShapeStyle(Theme.cell) : AnyShapeStyle(.clear), in: shape) }

    func glassButton(prominent: Bool = false, destructive: Bool = false, circle: Bool = false) -> some View {
        buttonStyle(Pill(prominent: prominent, destructive: destructive, large: true))
    }

    /// What every window and sheet begins with. The system would draw a blue ring around what has the focus.
    func brand() -> some View {
        font(.kwBody).foregroundStyle(Theme.text).buttonStyle(Quiet()).textFieldStyle(.plain).focusEffectDisabled().paletteTint()
    }
}

private struct Hover<S: Shape>: ViewModifier {
    let shape: S
    let on: Bool
    @State private var over = false

    func body(content: Content) -> some View { content.background(over && on ? Theme.fill : .clear, in: shape).onHover { over = $0 } }
}

extension Theme {
    /// The panels lie on the tinted ground of the window; the groups inside them are tinted in turn (`group`).
    static var panel: Color { cell }
    static var over: Color { text.opacity(0.12) }
    static let row: CGFloat = 18
}
