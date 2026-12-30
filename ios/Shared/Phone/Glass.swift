import SwiftUI

extension View {
    @ViewBuilder func glassPlate(in shape: some Shape, on: Bool = true) -> some View {
        if !on { self } else if #available(iOS 26, *) { glassEffect(.regular, in: shape) } else { background(.ultraThinMaterial, in: shape) }
    }

    /// The system's own glass button: `glassEffect(.interactive())` inside a label takes the touch from the button.
    func glassButton(prominent: Bool = false, destructive: Bool = false, circle: Bool = false) -> some View {
        modifier(GlassButton(prominent: prominent, destructive: destructive, circle: circle))
    }
}

private struct GlassButton: ViewModifier {
    let prominent, destructive, circle: Bool
    @Environment(\.isEnabled) private var enabled

    func body(content: Content) -> some View {
        Group {
            // Glass that cannot be pressed is only a smudge with a shadow.
            if prominent, !enabled { content.buttonStyle(.borderedProminent).foregroundStyle(Theme.faint) }
            else if #available(iOS 26, *) {
                if prominent { words(content.buttonStyle(.glassProminent)) } else { content.buttonStyle(.glass) }
            } else {
                if prominent { words(content.buttonStyle(.borderedProminent)) } else { content.buttonStyle(.bordered) }
            }
        }
        .buttonBorderShape(circle ? .circle : .capsule)
        .tint(prominent ? (!enabled ? Theme.fill : destructive ? Theme.danger : Theme.main) : nil)
    }

    /// The system writes in white, which is lost on the main colour of a palette that is light in the dark.
    private func words(_ button: some View) -> some View {
        button.foregroundStyle(destructive ? .white : Theme.mainOn)
    }
}
