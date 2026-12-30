import KeywardKit
import KeywardPlugins
import SwiftUI

/// The unlocked window: the three columns of the system. The middle one is as wide as a phone and holds the lists,
/// the screens shared with iOS among them; what is opened in it stands in the last one.
struct MainView: View {
    @Environment(AppModel.self) private var model
    @Environment(Desk.self) private var desk
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var columns = NavigationSplitViewVisibility.all

    /// The least widths of the three columns: a window below it folds the sidebar, and brings it back when it grows.
    private static let whole: CGFloat = 900

    var body: some View {
        @Bindable var model = model
        @Bindable var desk = desk
        NavigationSplitView(columnVisibility: $columns) {
            sidebar
        } content: {
            middle.environment(\.opensBeside, true).navigationSplitViewColumnWidth(min: 290, ideal: 340, max: 480)
        } detail: {
            last.navigationSplitViewColumnWidth(min: 380, ideal: 600)
        }
        .navigationSplitViewStyle(.balanced)
        .onGeometryChange(for: Bool.self) { $0.size.width >= Self.whole } action: { wide in withAnimation(still ? nil : .default) { columns = wide ? .all : .doubleColumn } }
        .sheet(item: $desk.new) { EditorView(draft: $0.draft) }
        .sheet(item: $desk.mapped) { RelationsSheet(id: $0.id) }
        .sheet(item: $desk.merging) { seed in NavigationStack { MergeView(group: seed.group) }.frame(width: 620, height: 640).brand() }
        .sheet(isPresented: $model.offersBiometric) {
            if let biometry = Shared.biometry() { BiometricOffer(biometry: biometry).frame(width: 400, height: 400).brand() }
        }
        .fullScreenCover(isPresented: Binding { model.showsRecoveryGate && !model.offersBiometric } set: { model.showsRecoveryGate = $0 }) { RecoveryGateView() }
    }

    @ViewBuilder private var sidebar: some View {
        #if DEBUG
        if let variant = SidebarVariant.chosen { SidebarChoice(variant: variant).navigationSplitViewColumnWidth(min: 226, ideal: 236, max: 300) }
        else { Sidebar().navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 300) }
        #else
        Sidebar().navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 300)
        #endif
    }

    @ViewBuilder private var middle: some View {
        if desk.items(model) != nil { ItemListPanel() } else { SectionScreen(section: desk.section).id(desk.section) }
    }

    @ViewBuilder private var nothing: some View {
        if [.settings, .plugins].contains(desk.section) || desk.section.plugin != nil { BrandScene(name: .locked) } else { Empty("Choose an item", scene: .locked) }
    }

    /// What the last column shows: another value is another screen.
    private var shown: String? {
        if let plugin = desk.section.plugin, desk.item == nil { return "\(plugin)|\(desk.plugins.trail(plugin).open.mapID(plugin))" }
        return desk.open
    }

    private var last: some View {
        ZStack {
            SwiftUI.NavigationStack {
                Group {
                    if let id = desk.item { ItemView(id: id) }
                    else if let plugin = desk.section.plugin, desk.plugins.hub.places[plugin] != nil { PluginDetail(plugin: plugin, open: desk.plugins.trail(plugin).open) }
                    else if let beside = desk.beside { beside.screen }
                    else {
                        // The toolbar keeps the buttons of the middle column over it only while the last one has something there.
                        nothing.page().withoutBand().toolbar { SwiftUI.ToolbarItem(placement: .primaryAction) { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) }.bareItem() }
                    }
                }
            }
            .id(shown).transition(still ? .identity : .opacity)
        }
        .animation(still ? nil : .smooth(duration: 0.2), value: shown)
        .background { Theme.back.ignoresSafeArea() }
    }
}

private extension SwiftUI.ToolbarContent {
    /// No glass under it.
    @SwiftUI.ToolbarContentBuilder func bareItem() -> some SwiftUI.ToolbarContent {
        if #available(macOS 26, *) { sharedBackgroundVisibility(.hidden) } else { self }
    }
}
