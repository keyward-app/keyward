import KeywardKit
import SwiftUI

/// The mode a held icon turns on, as on the phone's own home screen: icons sway, items are dragged,
/// folders are renamed, and a touch anywhere ends it.
private struct Sway: ViewModifier {
    let on: Bool
    let seed: Int
    @Environment(\.accessibilityReduceMotion) private var still

    func body(content: Content) -> some View {
        // By the clock: an animation that repeats forever goes on after the mode is over.
        TimelineView(.animation(minimumInterval: 1 / 60, paused: !on || still)) { context in
            // Neighbours out of step, or the whole screen rocks as one.
            let turn = context.date.timeIntervalSinceReferenceDate * 2 * .pi / (0.25 + Double(seed % 4) * 0.015) + Double(seed)
            let swing = on && !still ? sin(turn) : 0
            content.rotationEffect(.degrees(1.8 * swing)).offset(y: 0.5 * swing)
        }
    }
}

extension View {
    func sways(_ on: Bool, seed: Int) -> some View { modifier(Sway(on: on, seed: seed)) }
}

/// A tile that is not dragged itself: a touch opens it, a hold turns the mode on. The touch that turned it on does not end it.
struct HoldButton<Label: View>: View {
    @Binding var arranging: Bool
    let action: () -> Void
    @ViewBuilder let label: Label
    /// The finger that turned the mode on has not left yet.
    @State private var holding = false

    var body: some View {
        Button {
            if !arranging { action() } else if !holding { arranging = false }
        } label: { label }
            .buttonStyle(Hold(arranging: $arranging, holding: $holding))
    }
}

private struct Hold: ButtonStyle {
    @Binding var arranging: Bool
    @Binding var holding: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed && !arranging ? 0.7 : 1)
            .animation(.easeOut(duration: 0.16), value: configuration.isPressed)
            .task(id: configuration.isPressed) {
                guard configuration.isPressed else {
                    // The button's action comes after the press is over.
                    if holding, (try? await Task.sleep(for: .milliseconds(200))) != nil { holding = false }
                    return
                }
                guard !arranging, (try? await Task.sleep(for: .milliseconds(400))) != nil else { return }
                (arranging, holding) = (true, true)
            }
    }
}

/// A folder's name while the mode is on: a touch renames it.
struct FolderNameButton: View {
    let folder: Snapshot.Named
    var font = Font.caption
    @Binding var edit: FolderEdit?

    var body: some View {
        Button { edit = .rename(folder) } label: {
            HStack(spacing: 4) {
                Text(verbatim: folder.name).lineLimit(1)
                Image(systemName: "pencil").imageScale(.small).foregroundStyle(Theme.accent)
            }
            .font(font).foregroundStyle(.primary).padding(.horizontal, 8).padding(.vertical, 3)
            .background(Theme.cell, in: .capsule).frame(minHeight: 36).contentShape(.rect)
        }
        .buttonStyle(Press()).accessibilityLabel(Text("Rename folder")).accessibilityValue(Text(verbatim: folder.name))
    }
}
