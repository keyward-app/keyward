import AppKit
import AuthenticationServices
import SwiftUI

// Names of macOS 13.3 to 15 the shared screens use, for the build for macOS 13. A decoration the system lacks is dropped; whatever does
// something is done in the older way.

// MARK: Changes

extension View {
    func onChange<Value: Equatable>(of value: Value, initial: Bool = false, _ action: @escaping (Value, Value) -> Void) -> some View {
        modifier(Changed(value: value, initial: initial, action: action))
    }

    func onChange<Value: Equatable>(of value: Value, initial: Bool = false, _ action: @escaping () -> Void) -> some View {
        modifier(Changed(value: value, initial: initial) { _, _ in action() })
    }
}

/// The older system calls what was written for the view of before, with its values: the latest is kept here and called instead.
private struct Changed<Value: Equatable>: ViewModifier {
    final class Latest { var action: ((Value, Value) -> Void)? }

    let value: Value
    let initial: Bool
    let action: (Value, Value) -> Void
    @State private var latest = Latest()

    func body(content: Content) -> some View {
        latest.action = action
        return content.onAppear { if initial { latest.action?(value, value) } }.onChange(of: value) { [value, latest] now in latest.action?(value, now) }
    }
}

// MARK: Keys and focus

struct KeyPress { enum Result { case handled, ignored } }

extension View {
    /// Said after `focusable`, whose focus it goes by.
    func onKeyPress(_ key: KeyEquivalent, action: @escaping () -> KeyPress.Result) -> some View { modifier(KeyPresses(key: key, action: action)) }

    /// macOS 13 has no way to say it of one view, so its rings are turned off for the whole app.
    func focusEffectDisabled() -> some View {
        Rings.off
        return self
    }
}

private struct KeyPresses: ViewModifier {
    final class Watch {
        var action: (() -> KeyPress.Result)?
        var monitor: Any?
    }

    let key: KeyEquivalent
    let action: () -> KeyPress.Result
    @State private var watch = Watch()
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        watch.action = action
        return content.focused($focused).onChange(of: focused) { listen(focused) }.onDisappear { listen(false) }
    }

    private func listen(_ on: Bool) {
        watch.monitor.map(NSEvent.removeMonitor)
        watch.monitor = !on ? nil : NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [watch, key] event in
            event.charactersIgnoringModifiers == String(key.character) && watch.action?() == .handled ? nil : event
        }
    }
}

private enum Rings {
    static let off: Void = {
        for (type, name): (AnyClass, Selector) in [(NSView.self, #selector(getter: NSView.focusRingType)), (NSCell.self, #selector(getter: NSCell.focusRingType))] {
            guard let method = class_getInstanceMethod(type, name) else { continue }
            method_setImplementation(method, imp_implementationWithBlock({ _ in NSFocusRingType.none.rawValue } as @convention(block) (AnyObject) -> UInt))
        }
    }()
}

extension View {
    /// Before macOS 15 the field of the toolbar takes no focus from SwiftUI, so what asks for it (⌘F, `Desk.finds`) is heard here.
    func searchFocused(_: FocusState<Bool>.Binding) -> some View { modifier(Finding()) }
}

private struct Finding: ViewModifier {
    @Environment(Desk.self) private var desk: Desk?

    func body(content: Content) -> some View {
        content.onChange(of: desk?.finds) {
            guard let window = NSApp.windows.first(where: MainWindow.isMain), let frame = window.contentView?.superview, let field = Self.field(in: frame) else { return }
            window.makeFirstResponder(field)
        }
    }

    /// Nothing else in the window is an `NSSearchField`: the fields of the sheets are ours.
    private static func field(in view: NSView) -> NSSearchField? { view as? NSSearchField ?? view.subviews.lazy.compactMap(field).first }
}

/// The cursor after the last letter. Before macOS 15 a field does not tell of its cursor, so it is put there in the editor of the window:
/// otherwise all is selected, and the first letter typed replaces it.
struct TextSelection: Equatable {
    @MainActor init(insertionPoint _: String.Index) {
        Task { @MainActor in
            guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView else { return }
            editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        }
    }
}

extension TextField where Label == Text {
    init(_ title: LocalizedStringKey, text: Binding<String>, selection _: Binding<TextSelection?>, axis: Axis) { self.init(title, text: text, axis: axis) }
}

// MARK: Windows

extension NSApplication {
    /// Under a name of its own for Objective-C: newer systems have an `activate` there.
    @objc(keywardActivate) func activate() { activate(ignoringOtherApps: true) }
}

enum SceneLaunchBehavior { case presented }

extension Scene {
    /// The first window comes by itself unless the system remembers it closed, so it is not to remember.
    func defaultLaunchBehavior(_: SceneLaunchBehavior) -> some Scene {
        UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])
        return self
    }
}

enum BrowserOption { case includeHiddenFiles }

extension View {
    /// Said to the panel itself as it comes.
    func fileDialogBrowserOptions(_: BrowserOption) -> some View {
        onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { ($0.object as? NSOpenPanel)?.showsHiddenFiles = true }
    }
}

enum BarItem { case title }

extension View {
    func toolbar(removing _: BarItem) -> some View { background(Titleless()) }
    func toolbarBackgroundVisibility(_ visibility: Visibility, for bar: ToolbarPlacement) -> some View { toolbarBackground(visibility, for: bar) }
}

private struct Titleless: NSViewRepresentable {
    final class Mark: NSView {
        private weak var last: NSWindow?
        private var watch: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            watch = nil
            last?.titleVisibility = .visible
            last = window
            // SwiftUI sets it back as it makes the toolbar.
            watch = window?.observe(\.titleVisibility, options: .initial) { window, _ in
                MainActor.assumeIsolated { if window.titleVisibility != .hidden { window.titleVisibility = .hidden } }
            }
        }
    }

    func makeNSView(context _: Context) -> Mark { Mark() }
    func updateNSView(_: Mark, context _: Context) {}
}

// MARK: Looks

/// The forms macOS 13 knows for its buttons are corners alone, so `Buttons` gets styles of ours with the same names.
enum ButtonBorderShape { case capsule, circle }

private extension EnvironmentValues { @Entry var buttonForm = ButtonBorderShape.capsule }

extension View {
    func buttonBorderShape(_ shape: ButtonBorderShape) -> some View { environment(\.buttonForm, shape) }
}

struct BorderedButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, prominent: false) }
}

struct BorderedProminentButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, prominent: true) }
}

private struct Face: View {
    let configuration: ButtonStyleConfiguration
    let prominent: Bool
    @Environment(\.buttonForm) private var form
    @Environment(\.controlSize) private var size
    @Environment(\.isEnabled) private var enabled

    private var height: CGFloat { size == .large ? 32 : size == .small || size == .mini ? 22 : 28 }

    var body: some View {
        configuration.label.lineLimit(1).padding(.horizontal, form == .circle ? 0 : 13).frame(minWidth: height, minHeight: height)
            .background { if prominent { Capsule().fill(.tint) } else { Capsule().fill(Theme.fill) } }
            .contentShape(.capsule).opacity(!enabled ? 0.5 : configuration.isPressed ? 0.7 : 1)
    }
}

extension Text {
    func foregroundStyle(_ colour: Color) -> Text { foregroundColor(colour) }
}

enum BounceBehavior { case basedOnSize }
enum MarginPlacement { case scrollContent }

extension View {
    @ViewBuilder func scrollBounceBehavior(_ behavior: BounceBehavior, axes: Axis.Set = .vertical) -> some View {
        if #available(macOS 13.3, *) { scrollBounceBehavior(ScrollBounceBehavior.basedOnSize, axes: axes) } else { self }
    }

    func contentMargins(_: Edge.Set, _ length: CGFloat, for _: MarginPlacement) -> some View {
        safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: length) }.safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: length) }
    }
}

extension View {
    func matchedTransitionSource(id _: some Hashable, in _: Namespace.ID) -> some View { self }
}

enum SymbolEffect { case replace }

extension ContentTransition {
    static func symbolEffect(_: SymbolEffect) -> ContentTransition { .opacity }
}

/// A trackpad's tap: left out.
enum SensoryFeedback { case selection, error, warning, alignment }

extension View {
    func sensoryFeedback(_: SensoryFeedback, trigger _: some Equatable) -> some View { self }
    func sensoryFeedback<Value: Equatable>(_: SensoryFeedback, trigger _: Value, condition _: @escaping (Value, Value) -> Bool) -> some View { self }
}

/// One number moved in steps, which is all that a refusal needs.
struct LinearKeyframe {
    let value: Double
    let duration: TimeInterval
    init(_ value: Double, duration: TimeInterval) { (self.value, self.duration) = (value, duration) }
}

@resultBuilder enum Keyframes {
    static func buildBlock(_ frames: LinearKeyframe...) -> [LinearKeyframe] { frames }
}

extension View {
    func keyframeAnimator<Trigger: Equatable, Drawn: View>(initialValue: Double, trigger: Trigger, @ViewBuilder content: @escaping (Animated<Self>, Double) -> Drawn,
                                                           @Keyframes keyframes: (Double) -> [LinearKeyframe]) -> some View {
        Steps(base: Animated(content: self), start: initialValue, trigger: trigger, draw: content, frames: keyframes(initialValue))
    }
}

struct Animated<Content: View>: View {
    let content: Content
    var body: some View { content }
}

private struct Steps<Base: View, Trigger: Equatable, Drawn: View>: View {
    let base: Base
    let start: Double
    let trigger: Trigger
    let draw: (Base, Double) -> Drawn
    let frames: [LinearKeyframe]
    @State private var value: Double?

    var body: some View {
        draw(base, value ?? start).onChange(of: trigger) {
            Task {
                for frame in frames {
                    withAnimation(.linear(duration: frame.duration)) { value = frame.value }
                    try? await Task.sleep(for: .seconds(frame.duration))
                }
            }
        }
    }
}

struct ContentUnavailableView<Name: View, Description: View>: View {
    private let name: Name
    private let description: Description

    init(@ViewBuilder label: () -> Name, @ViewBuilder description: () -> Description = { EmptyView() }) { (name, self.description) = (label(), description()) }

    var body: some View {
        VStack(spacing: 10) {
            name.font(.kwLead.weight(.bold))
            description.font(.kwSecond).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center).padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension ContentUnavailableView where Name == Label<Text, Image>, Description == Text? {
    init(_ title: LocalizedStringKey, image: String, description: Text? = nil) { self.init { Label(title, image: image) } description: { description } }
}

extension Button where Label == SwiftUI.Label<Text, Image> {
    init(_ title: LocalizedStringKey, image: ImageResource, role: ButtonRole? = nil, action: @escaping () -> Void) {
        self.init(role: role, action: action) { SwiftUI.Label { Text(title) } icon: { Image(image) } }
    }
}

extension Menu where Label == SwiftUI.Label<Text, Image> {
    init(_ title: LocalizedStringKey, image: ImageResource, @ViewBuilder content: () -> Content) {
        self.init(content: content) { SwiftUI.Label { Text(title) } icon: { Image(image) } }
    }
}

// MARK: The system around

/// The second step of signing in on a page of the server.
@MainActor struct WebSession {
    enum Callback { case customScheme(String) }
    enum Browser { case ephemeral }

    private final class Place: NSObject, ASWebAuthenticationPresentationContextProviding {
        func presentationAnchor(for _: ASWebAuthenticationSession) -> ASPresentationAnchor { NSApp.keyWindow ?? NSApp.mainWindow ?? ASPresentationAnchor() }
    }

    func authenticate(using url: URL, callback: Callback, preferredBrowserSession _: Browser, additionalHeaderFields _: [String: String]) async throws -> URL {
        guard case .customScheme(let scheme) = callback else { throw CancellationError() }
        // Nobody else holds either of them until the answer.
        let place = Place()
        var session: ASWebAuthenticationSession?
        defer { withExtendedLifetime((place, session)) {} }
        return try await withCheckedThrowingContinuation { waiting in
            // One that cannot begin may tell its handler too, and an answer is taken once.
            let left = Mutex<CheckedContinuation<URL, any Error>?>(waiting)
            let answer = { @Sendable (result: Result<URL, any Error>) in left.withLock { $0.take() }?.resume(with: result) }
            let one = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) { url, error in
                answer(url.map(Result.success) ?? .failure(error ?? CancellationError()))
            }
            one.presentationContextProvider = place
            one.prefersEphemeralWebBrowserSession = true
            session = one
            if !one.start() { answer(.failure(ASWebAuthenticationSessionError(.presentationContextInvalid))) }
        }
    }
}

extension EnvironmentValues {
    var webAuthenticationSession: WebSession { WebSession() }
}

@MainActor enum AccessibilityNotification {
    struct Announcement {
        let text: String
        init(_ text: String) { self.text = text }

        @MainActor func post() {
            guard let window = NSApp.mainWindow ?? NSApp.keyWindow else { return }
            NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
    }
}

extension NSTextContentType {
    // The names newer systems have for them; this one passes over a name it does not know.
    static var emailAddress: NSTextContentType { .init(rawValue: "NSTextContentTypeEmailAddress") }
    static var URL: NSTextContentType { .init(rawValue: "NSTextContentTypeURL") }
}

/// Codes and passkeys are for a list of the system that the Mac app never fills: it has no part that would answer (`AutoFillIndex`).
protocol ASCredentialIdentity {}
extension ASPasswordCredentialIdentity: ASCredentialIdentity {}

struct ASOneTimeCodeCredentialIdentity: ASCredentialIdentity {
    init(serviceIdentifier _: ASCredentialServiceIdentifier, label _: String, recordIdentifier _: String?) {}
}

struct ASPasskeyCredentialIdentity: ASCredentialIdentity {
    init(relyingPartyIdentifier _: String, userName _: String, credentialID _: Data, userHandle _: Data, recordIdentifier _: String?) {}
}

/// Offered only to an app with a part for AutoFill (`Shared.hasGroup`), so never on a Mac.
enum ASSettingsHelper { static func openCredentialProviderAppSettings() {} }

extension ASCredentialIdentityStore {
    func replaceCredentialIdentities(_ all: [any ASCredentialIdentity]) async throws {
        try await replaceCredentialIdentities(with: all.compactMap { $0 as? ASPasswordCredentialIdentity })
    }
}

/// Two fingers apart, under the older name of the gesture.
struct MagnifyGesture: Gesture {
    struct Value: Equatable { let magnification: CGFloat }
    var minimumScaleDelta: CGFloat = 0.01

    var body: some Gesture<Value> { MagnificationGesture(minimumScaleDelta: minimumScaleDelta).map(Value.init) }
}
