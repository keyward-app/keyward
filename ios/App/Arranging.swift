import KeywardKit
import SwiftUI

/// The mode a held icon turns on, as on the phone's own home screen: icons sway, items are dragged,
/// a touched one grows and can be renamed, and a touch beside them ends it.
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

/// A tile that is not dragged itself: a touch opens it, in the mode too, and a hold turns the mode on. The touch that turned it on does not end it.
struct HoldButton<Label: View>: View {
    @Binding var arranging: Bool
    let action: () -> Void
    @ViewBuilder let label: Label
    /// The finger that turned the mode on has not left yet.
    @State private var holding = false

    var body: some View {
        Button {
            if !holding { action() }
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

/// The name of what has grown out of its tile, changed in place.
struct NameField: View {
    let name: String
    var focus = false
    let save: (String) -> Void
    @State private var typed = ""
    @State private var saved = ""
    @FocusState private var editing: Bool

    var body: some View {
        HStack(spacing: 8) {
            TextField("Name", text: $typed).font(.title2.weight(.semibold)).multilineTextAlignment(.center)
                .focused($editing).submitLabel(.done).onSubmit(commit).fixedSize(horizontal: typed.count < 18, vertical: true)
            if editing, !typed.isEmpty {
                Button { typed = "" } label: { Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary).frame(width: 30, height: 44).contentShape(.rect) }
                    .buttonStyle(.plain).accessibilityLabel(Text("Clear"))
            }
        }
        .padding(.horizontal, 18).frame(minWidth: 140, minHeight: 48).glassPlate(in: .capsule)
        .contentShape(.capsule).onTapGesture { editing = true }
        .onAppear { (typed, saved) = (name, name); if focus { editing = true } }
        .onChange(of: editing) { if !editing { commit() } }
        .onDisappear(perform: commit)
    }

    private func commit() {
        let new = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !new.isEmpty else { return typed = saved }
        guard new != saved else { return }
        saved = new
        save(new)
    }
}

/// An item grown out of its tile while the mode is on: here it is renamed. A touch beside it puts it back.
struct ItemPanel: View {
    let item: Item
    let close: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 22) {
            ItemIcon(item: item, size: 132)
            NameField(name: item.name, focus: true) { model.move(item, .name($0)) }.onSubmit(close)
        }
        .padding(.horizontal, 24).frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(.rect).onTapGesture(perform: close)
        .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal).accessibilityAction(.escape, close)
    }
}

/// The minus on the corner of an item while the mode is on.
struct RemoveBadge: View {
    let item: Item
    @Environment(AppModel.self) private var model
    @State private var asking = false

    var body: some View {
        Button { asking = true } label: {
            Image(systemName: "minus").font(.system(size: 12, weight: .bold)).foregroundStyle(.black)
                .frame(width: 23, height: 23).background(Color(white: 0.72).opacity(0.94), in: .circle)
                .frame(width: 40, height: 40).contentShape(.rect)
        }
        .buttonStyle(Press()).accessibilityLabel(Text("Move to trash")).accessibilityValue(Text(verbatim: item.name))
        .alert("Move “\(item.label.title)” to the trash?", isPresented: $asking) {
            Button("Move to trash", role: .destructive) { model.move(item, .trash) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("It can be restored from there.") }
    }
}
