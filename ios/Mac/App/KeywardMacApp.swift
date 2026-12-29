import KeywardKit
import SwiftUI

@main
struct KeywardMacApp: App {
    @State private var model: AppModel
    @State private var desk: Desk
    @NSApplicationDelegateAdaptor(AppEnd.self) private var end
    @AppStorage("appearance", store: Shared.defaults) private var appearance = Appearance.system
    @AppStorage("language", store: Shared.defaults) private var language = Language.system

    init() {
        #if DEBUG
        Demo.prepare()
        #endif
        Language.adopt()
        Ringless.watch()
        _model = State(initialValue: AppModel())
        _desk = State(initialValue: Desk())
    }

    var body: some Scene {
        Window("keyward", id: "main") {
            ZStack {
                switch model.phase {
                case .signedOut: SignInView().withoutBar()
                case .locked: LockView().id(model.slot).withoutBar()
                case .unlocked: MainView().id(model.slot)
                }
            }
            .frame(minWidth: 760, maxWidth: .infinity, minHeight: 540, maxHeight: .infinity)
            .background { Theme.back.ignoresSafeArea() }
            .sheet(item: $model.adding, onDismiss: model.dropUnfinished) { new in
                NavigationStack {
                    SignInView(slot: new.id).bar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.adding = nil } } }
                }
            }
            .fullScreenCover(item: $model.keepass, onDismiss: model.closeKeePass) { KeePassSheet(session: $0) }
            .environment(model).environment(desk).brand()
            .preferredColorScheme(appearance.scheme)
            .environment(\.locale, language.locale)
            .task {
                Guard.shared.watch(model)
                Arrows.watch(model, desk)
                await model.start()
                #if DEBUG
                await Demo.open(model, desk)
                #endif
            }
            .task { await model.watchIdle() }
            .onChange(of: model.phase) { _, now in if now != .unlocked { desk.clear() } }
            .onReceive(NotificationCenter.default.publisher(for: Wipe.done)) { _ in Task { await model.reset() } }
            .alert("Something went wrong", isPresented: Binding { model.problem != nil } set: { if !$0 { model.problem = nil } }) {
                Button("OK") {}
            } message: { Text(model.problem ?? "") }
            .alert("New organization: \(model.joined ?? "")", isPresented: Binding { model.joined != nil } set: { if !$0 { model.joined = nil } }) {
                Button("OK") {}
            } message: { Text("If you did not join it, save nothing there: its owner reads everything inside.") }
        }
        .windowToolbarStyle(.unified).defaultSize(width: 1180, height: 760)
        .commands { DeskCommands(model: model, desk: desk).body }
    }
}

/// What is ours on the clipboard and on the disk does not stay after the app.
final class AppEnd: NSObject, NSApplicationDelegate {
    func applicationWillTerminate(_: Notification) {
        Platform.clearOwn()
        AttachmentTempStore.shared.cleanup()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { true }
}

private extension View {
    /// Only the traffic lights over the ground of the screen.
    func withoutBar() -> some View { toolbar(removing: .title).toolbarBackgroundVisibility(.hidden, for: .windowToolbar) }
}
