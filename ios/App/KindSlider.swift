import KeywardKit
import SwiftUI

/// Leaves items of one kind on the home screen. A touch chooses a kind, a second one lets go of it,
/// and a finger that slides along moves the choice with it.
struct KindSlider: View {
    static let height: CGFloat = 40

    let kinds: [ItemKind]
    @Binding var chosen: ItemKind?
    @State private var sliding = false
    @Environment(\.accessibilityReduceMotion) private var still

    private static let inset: CGFloat = 4, narrow: CGFloat = 50, wide: CGFloat = 128

    var body: some View {
        GeometryReader { space in
            let width = space.size.width - Self.inset * 2, active = chosen.flatMap(kinds.firstIndex)
            HStack(spacing: 0) {
                ForEach(kinds, id: \.self) { kind in
                    HStack(spacing: 7) {
                        Image(decorative: kind.icon).font(.system(size: 15, weight: .medium))
                        if kind == chosen { Text(kind.short).font(.footnote.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8).transition(.opacity) }
                    }
                    .padding(.horizontal, kind == chosen ? 10 : 0)
                    .foregroundStyle(kind == chosen ? Theme.mainOn : Theme.dim)
                    .frame(width: side(kind == chosen, width), height: Self.height - Self.inset * 2).contentShape(.rect)
                    .accessibilityElement(children: .ignore).accessibilityLabel(Text(kind.single))
                    .accessibilityAddTraits(kind == chosen ? [.isButton, .isSelected] : .isButton)
                    .accessibilityAction { choose(kind == chosen ? nil : kind) }
                }
            }
            .background(alignment: .leading) {
                if let active {
                    let x = CGFloat(active) * side(false, width)
                    Capsule().fill(Theme.main).opacity(sliding ? 0 : 1).frame(width: side(true, width)).offset(x: x).transition(.opacity)
                    // Under the finger a drop of glass a little larger than the bar, as in the system's tab bar. Below the words: glass over them blurs them.
                    if sliding { Color.clear.frame(width: side(true, width) + 10, height: Self.height + 8).lens().offset(x: x - 5).transition(.opacity) }
                }
            }
            .padding(Self.inset).glassPlate(in: .capsule).contentShape(.capsule)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { touch in
                    guard sliding || abs(touch.translation.width) > 8 else { return }
                    withAnimation(.easeOut(duration: 0.16)) { sliding = true }
                    choose(kind(at: touch.location.x, width))
                }
                .onEnded { touch in
                    if !sliding, abs(touch.translation.height) < 12 {
                        let touched = kind(at: touch.location.x, width)
                        choose(touched == chosen ? nil : touched)
                    }
                    withAnimation(.easeOut(duration: 0.2)) { sliding = false }
                })
        }
        // The same width with a choice and without one: it must not move under the finger.
        .frame(maxWidth: Self.wide + Self.narrow * CGFloat(kinds.count - 1) + Self.inset * 2).frame(height: Self.height)
        .sensoryFeedback(.selection, trigger: chosen)
    }

    /// The chosen one takes what the narrow ones leave.
    private func side(_ isChosen: Bool, _ width: CGFloat) -> CGFloat {
        guard chosen != nil else { return width / CGFloat(kinds.count) }
        let narrow = min(Self.narrow, width / CGFloat(kinds.count))
        return isChosen ? width - narrow * CGFloat(kinds.count - 1) : narrow
    }

    private func kind(at x: CGFloat, _ width: CGFloat) -> ItemKind {
        var end = Self.inset
        for kind in kinds {
            end += side(kind == chosen, width)
            if x < end { return kind }
        }
        return kinds[kinds.count - 1]
    }

    private func choose(_ kind: ItemKind?) {
        guard kind != chosen else { return }
        withAnimation(still ? .easeOut(duration: 0.16) : .spring(duration: 0.3, bounce: 0.1)) { chosen = kind }
    }
}

private extension ItemKind {
    /// Fits beside the icon in every language.
    var short: LocalizedStringKey { self == .identity ? "Identity (short)" : single }
}

private extension View {
    @ViewBuilder func lens() -> some View {
        if #available(iOS 26, macOS 26, *) { glassEffect(.regular.tint(Theme.main), in: .capsule) } else { background(Theme.main, in: .capsule) }
    }
}
