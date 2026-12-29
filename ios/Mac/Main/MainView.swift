import KeywardKit
import SwiftUI

/// The unlocked window: a sidebar on the ground, then panels on it.
struct MainView: View {
    @Environment(AppModel.self) private var model
    @Environment(Desk.self) private var desk
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        @Bindable var model = model
        @Bindable var desk = desk
        GeometryReader { space in
            let narrow = space.size.width < Desk.narrow
            HStack(spacing: 8) {
                if !narrow { Sidebar().frame(width: 224) }
                panels(narrow)
            }
            .padding(.horizontal, 10).padding(.bottom, 10)
            // Without the sidebar the traffic lights would lie on the list.
            .padding(.top, narrow ? Desk.strip : 10)
            .overlay(alignment: .topLeading) {
                if narrow {
                    Button { desk.aside = true } label: { Image("sidebar.left").font(.kwBody) }
                        .accessibilityLabel(Text("Main navigation")).padding(.leading, 78).padding(.top, 5)
                }
            }
            .overlay(alignment: .leading) { if narrow { aside } }
        }
        .sheet(item: $desk.new) { EditorView(draft: $0.draft) }
        .sheet(isPresented: $model.offersBiometric) {
            if let biometry = Shared.biometry() { BiometricOffer(biometry: biometry).frame(width: 400, height: 400).background(Theme.panel) }
        }
        .fullScreenCover(isPresented: Binding { model.showsRecoveryGate && !model.offersBiometric } set: { model.showsRecoveryGate = $0 }) { RecoveryGateView() }
    }

    @ViewBuilder private func panels(_ narrow: Bool) -> some View {
        if desk.items(model) != nil {
            HStack(spacing: 0) {
                ItemListPanel().frame(width: narrow ? min(desk.listWidth, 290) : desk.listWidth).panel()
                Divide()
                Group {
                    if let id = desk.item { NavigationStack { ItemView(id: id) }.id(id) }
                    else { Empty("Choose an item", scene: .locked).frame(maxWidth: .infinity, maxHeight: .infinity) }
                }
                .panel()
            }
        } else {
            SectionScreen(section: desk.section).id(desk.section).panel()
        }
    }

    private var aside: some View {
        ZStack(alignment: .leading) {
            if desk.aside {
                Color.black.opacity(0.35).onTapGesture { desk.aside = false }.transition(.opacity)
                Sidebar().padding(.horizontal, 8).padding(.vertical, 10).frame(width: 248).background(Theme.back)
                    .transition(still ? .opacity : .move(edge: .leading)).onExitCommand { desk.aside = false }
            }
        }
        .animation(.easeOut(duration: 0.24), value: desk.aside)
    }
}

/// The gap between the list and the item: dragged, it changes the width of the list.
private struct Divide: View {
    @Environment(Desk.self) private var desk
    @State private var from: Double?

    var body: some View {
        Color.clear.frame(width: 10).contentShape(.rect).pointerStyle(.columnResize)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { drag in
                    let start = from ?? desk.listWidth
                    from = start
                    desk.listWidth = min(max(start + drag.translation.width, Desk.least), Desk.most)
                }
                .onEnded { _ in from = nil })
            .onTapGesture(count: 2) { desk.listWidth = 320 }
            .accessibilityHidden(true)
    }
}

extension View {
    /// A panel on the ground of the window.
    func panel() -> some View {
        frame(maxHeight: .infinity).background(Theme.panel).clipShape(.rect(cornerRadius: Theme.card, style: .continuous))
            .background { RoundedRectangle(cornerRadius: Theme.card, style: .continuous).fill(Theme.panel).panelShadow() }
    }
}
