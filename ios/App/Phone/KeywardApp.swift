import KeywardKit
import SwiftUI

@main
struct KeywardApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scene
    @AppStorage("appearance", store: Shared.defaults) private var appearance = Appearance.system
    @AppStorage("language", store: Shared.defaults) private var language = Language.system

    init() { Language.adopt() }

    var body: some Scene {
        WindowGroup {
            ZStack {
                switch model.phase {
                case .signedOut: SignInView()
                case .locked: LockView().id(model.slot)
                case .unlocked: MainView().id(model.slot)
                }
            }
            .sheet(item: $model.adding, onDismiss: model.dropUnfinished) { new in
                NavigationStack {
                    SignInView(slot: new.id)
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.adding = nil } } }
                }
            }
            .fullScreenCover(item: $model.keepass, onDismiss: model.closeKeePass) { KeePassSheet(session: $0) }
            .environment(model).paletteTint()
            .preferredColorScheme(appearance.scheme)
            .environment(\.locale, language.locale)
            // Curly quotes and long dashes would silently change a password typed with the eye open.
            .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { note in
                guard let field = note.object as? UITextField else { return }
                field.smartQuotesType = .no
                field.smartDashesType = .no
            }
            .task { await model.start() }
            .task { await model.watchIdle() }
            .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidChangeNotification)) { _ in model.used() }
            .onReceive(NotificationCenter.default.publisher(for: UITextView.textDidChangeNotification)) { _ in model.used() }
            .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.elementFocusedNotification)) { _ in model.used() }
            .onReceive(NotificationCenter.default.publisher(for: Wipe.done)) { _ in Task { await model.reset() } }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in Task { await model.phoneLocked() } }
            .onChange(of: scene) { _, now in
                if now == .active { TouchWatch.install { model.used() } }
                Cover.show(now != .active && (model.phase == .unlocked || model.typesPhrase))
                Task { await model.scene(now) }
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
        }
    }
}

/// Sees that the screen is touched and takes nothing from whoever the touch is for.
private final class TouchWatch: UIGestureRecognizer {
    private var seen: () -> Void = {}

    static func install(_ seen: @escaping () -> Void) {
        for window in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).flatMap(\.windows)
        where window.gestureRecognizers?.contains(where: { $0 is TouchWatch }) != true {
            let watch = TouchWatch()
            watch.seen = seen
            watch.cancelsTouchesInView = false
            window.addGestureRecognizer(watch)
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        seen()
        state = .failed
    }
}

/// The app switcher keeps a picture of the screen: it gets this one. A window of its own, to lie over open sheets too.
@MainActor private enum Cover {
    private static var window: UIWindow?

    static func show(_ on: Bool) {
        guard on else { window = nil; return }
        guard window == nil, let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        let cover = UIWindow(windowScene: scene)
        cover.windowLevel = .alert + 1
        cover.rootViewController = UIHostingController(rootView: Backdrop().overlay { BrandMark(size: 96) })
        cover.isHidden = false
        window = cover
    }
}

struct MainView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        TabView {
            Tab("Vault", image: "square.grid.2x2") { NavigationStack { HomeView() }.paletteTint() }
            Tab("Codes", image: "clock") { NavigationStack { CodesView() }.paletteTint() }
            Tab("Passkeys", image: "person.badge.key") { NavigationStack { PasskeysView() }.paletteTint() }
            Tab("Files", image: "paperclip") { NavigationStack { AttachmentsScreen(item: nil) { $0() } }.paletteTint() }
            Tab(role: .search) { NavigationStack { SearchView() }.paletteTint() }
        }
        .tint(Theme.accent)
        .sheet(isPresented: $model.offersBiometric) {
            if let biometry = Shared.biometry() { BiometricOffer(biometry: biometry) }
        }
        .fullScreenCover(isPresented: Binding { model.showsRecoveryGate && !model.offersBiometric } set: { model.showsRecoveryGate = $0 }) {
            RecoveryGateView()
        }
    }
}