import KeywardDaemon
import KeywardKit
import KeywardPlugins
import SwiftUI

@main
struct KeywardMacApp: App {
    @State private var model: AppModel
    @State private var desk: Desk
    @State private var filler: Filler
    @NSApplicationDelegateAdaptor(AppEnd.self) private var end
    @Environment(\.openWindow) private var openWindow
    @AppStorage("menuBar", store: Shared.defaults) private var inMenuBar = !Demo.isOn
    @AppStorage("appearance", store: Shared.defaults) private var appearance = Appearance.system
    @AppStorage("language", store: Shared.defaults) private var language = Language.system

    init() {
        #if DEBUG
        Demo.prepare()
        #endif
        Language.adopt()
        Ringless.watch()
        let model = AppModel()
        model.onLeave = { SecretGate.shared.end() }
        let session = DaemonSession(defaults: Shared.defaults)
        #if DEBUG
        let source: any PluginSource = Demo.isOn ? DemoDaemon() : DaemonPlugins(session)
        let admin = Demo.isOn ? DaemonAdmin(DemoAdmin()) : DaemonAdmin()
        let service = Demo.isOn ? DemoMac.service() : ServiceInstaller()
        #else
        let (source, admin, service) = (DaemonPlugins(session), DaemonAdmin(), ServiceInstaller())
        #endif
        // A change of the service that the power broke off is set right before anybody needs it.
        Task.detached { try? service.recover() }
        let desk = Desk(plugins: PluginDesk(source, session, admin: admin, service: service))
        _model = State(initialValue: model)
        _desk = State(initialValue: desk)
        _filler = State(initialValue: Filler(model))
    }

    var body: some Scene {
        Window("keyward", id: MainWindow.id) {
            MainWindowView()
                .environment(model).environment(desk).environment(desk.plugins).environment(filler).dressed()
                .preferredColorScheme(appearance.scheme)
                // The whole app as well: the text cursor takes its colour in the look of the app, not of the window.
                .onChange(of: appearance, initial: true) { follow(appearanceOf: NSApplication.shared) }
                .environment(\.locale, language.locale)
                .onChange(of: language) { _, now in Task { await desk.plugins.hub.speak(now.locale.language.languageCode?.identifier ?? "en") } }
                .task {
                    MainWindow.open = { openWindow(id: MainWindow.id) }
                    end.start { begin() }
                }
                .onReceive(NotificationCenter.default.publisher(for: Wipe.done)) { _ in Task { await model.reset() } }
        }
        .windowToolbarStyle(.unified).defaultSize(width: 1180, height: 760)
        // The app does not start with the menu bar item alone, however it was left: what goes on without a window begins in one.
        .defaultLaunchBehavior(.presented)
        .commands { DeskCommands(model: model, desk: desk).body }
        MenuBarExtra(isInserted: $inMenuBar) { MenuBarMenu(model: model, desk: desk, filler: filler) } label: { Image("MenuBar").accessibilityLabel(Text(verbatim: "keyward")) }
    }

    /// Once for the app and not for a window: the window may be closed and opened again, and all this goes on without it.
    private func begin() {
        let session = desk.plugins.session
        Guard.shared.watch(model) { session.userIsActive() }
        // The demo has a daemon of its own and never speaks to the real one.
        if !Demo.isOn { DaemonLink.shared.join(model, desk.plugins) }
        Arrows.watch(model, desk)
        filler.register()
        // The daemon is spoken to only while the vault is open here.
        follow { model.phase } _: { if $0 == .unlocked { desk.plugins.hub.start() } else { desk.plugins.hub.stop(); desk.clear() } }
        follow { model.snapshot } _: { snapshot in
            desk.safety.take(snapshot)
            filler.vaultChanged()
        }
        follow { model.phase } _: { _ in filler.vaultChanged() }
        Task { await model.watchIdle() }
        Task {
            await model.start()
            #if DEBUG
            await Demo.open(model, desk, filler)
            #endif
        }
    }
}

/// The window. A view and not the body of the app: what shows or hides a vault stands where a change of the model surely draws again.
private struct MainWindowView: View {
    @Environment(AppModel.self) private var model
    @Environment(Desk.self) private var desk

    var body: some View {
        @Bindable var model = model
        @Bindable var desk = desk
        ZStack {
            switch model.phase {
            case .signedOut: SignInView().withoutBar()
            case .locked: LockView().id(model.slot).withoutBar()
            case .unlocked: MainView().id(model.slot)
            }
        }
        .frame(minWidth: 760, maxWidth: .infinity, minHeight: 540, maxHeight: .infinity)
        .background { Theme.back.ignoresSafeArea() }
        .repainted()
        .sheet(item: $model.adding, onDismiss: model.dropUnfinished) { new in
            NavigationStack {
                SignInView(slot: new.id).bar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.adding = nil } } }
            }
        }
        .fullScreenCover(item: $model.keepass, onDismiss: model.closeKeePass) { KeePassSheet(session: $0) }
        .sheet(isPresented: $desk.generates) {
            NavigationStack { GeneratorView().bar { ToolbarItem(placement: .cancellationAction) { Button("Close") { desk.generates = false } } } }.frame(width: 440, height: 560)
        }
        .alert("Something went wrong", isPresented: Binding { model.problem != nil } set: { if !$0 { model.problem = nil } }) {
            Button("OK") {}
        } message: { Text(model.problem ?? "") }
        .alert("Email changed", isPresented: Binding { model.movedTo != nil } set: { if !$0 { model.movedTo = nil } }) {
            Button("OK") {}
        } message: { Text("The session has ended. Sign in with \(model.movedTo ?? "") and the same master password.") }
        .alert("New organization: \(model.joined ?? "")", isPresented: Binding { model.joined != nil } set: { if !$0 { model.joined = nil } }) {
            Button("OK") {}
        } message: { Text("If you did not join it, save nothing there: its owner reads everything inside.") }
        .alert("The security chip did not make a key for Touch ID", isPresented: $model.chipRefused) {
            Button("Try again") { Task { await model.setBiometric(true) } }
            Button("Turn on without the chip", role: .destructive) { Task { await model.setBiometric(true, chipless: true) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text.withoutChip }
    }
}

/// What is ours on the clipboard and on the disk does not stay after the app.
@MainActor final class AppEnd: NSObject, NSApplicationDelegate {
    private var hasStarted = false

    func start(_ work: () -> Void) {
        guard !hasStarted else { return }
        hasStarted = true
        work()
    }

    func applicationDidFinishLaunching(_: Notification) {
        ScreenPictures.watch()
        NotificationCenter.default.addObserver(self, selector: #selector(closed), name: NSWindow.willCloseNotification, object: nil)
    }

    @objc private func closed(_ note: Notification) {
        if let window = note.object as? NSWindow, MainWindow.isMain(window) { MainWindow.closed() }
    }

    /// A click in the Dock, or the app opened once more from Finder.
    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { MainWindow.show() }
        return hasVisibleWindows
    }

    func applicationWillTerminate(_: Notification) {
        Platform.clearOwn()
        AttachmentTempStore.shared.cleanup()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { !Shared.staysInMenuBar }
}

private extension View {
    /// Only the traffic lights over the ground of the screen.
    func withoutBar() -> some View { toolbar(removing: .title).toolbarBackgroundVisibility(.hidden, for: .windowToolbar) }
}
