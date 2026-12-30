#if DEBUG
import AppKit

/// `-demoHidden YES`: the demo lives in memory alone. Its windows are transparent from birth and nothing can make them otherwise, and the
/// app is a background one, which has no place in the Dock, no menu bar and no way to the front. Whatever of it cannot be had ends the app.
@MainActor enum DemoHidden {
    /// Before there is an application: the Dock learns what kind it is as it begins.
    static func begin() {
        guard Demo.isHidden else { return }
        guard NSApp == nil, let info = CFBundleGetInfoDictionary(CFBundleGetMainBundle()) as? NSMutableDictionary else { fail("the application has begun already") }
        info["LSBackgroundOnly"] = "1"
        noWindowShows()
        noActivation()
        NSApplication.shared.setActivationPolicy(.prohibited)
        guard NSApp.activationPolicy() == .prohibited else { fail("it is not a background application") }
        let probe = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: .titled, backing: .buffered, defer: true)
        guard probe.alphaValue == 0 else { fail("a window begins visible") }
        probe.alphaValue = 1
        guard probe.alphaValue == 0 else { fail("a window can be made visible") }
    }

    /// Drawn as a window in use, with its colours, though the system has given it no focus and knows nothing of this.
    static func looksActive(_ window: NSWindow) {
        guard Demo.isHidden else { return }
        let yes = { _ in true } as @convention(block) (AnyObject) -> Bool
        for name in ["isKeyWindow", "isMainWindow", "_hasActiveAppearance", "_hasActiveControls"] where window.responds(to: Selector(name)) { replace(Selector(name), yes) }
        replace(#selector(getter: NSApplication.isActive), yes, of: NSApplication.self)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        for one in [window, window.attachedSheet].compactMap(\.self) {
            one.becomeMain()
            one.becomeKey()
        }
    }

    private static func fail(_ why: String) -> Never {
        print("not hidden:", why)
        exit(3)
    }

    private static func noWindowShows() {
        let alpha = #selector(setter: NSWindow.alphaValue)
        typealias SetAlpha = @convention(c) (NSWindow, Selector, CGFloat) -> Void
        let setAlpha = unsafeBitCast(method(alpha), to: SetAlpha.self)
        replace(alpha, { window, _ in setAlpha(window, alpha, 0) } as @convention(block) (NSWindow, CGFloat) -> Void)

        let create = #selector(NSWindow.init(contentRect:styleMask:backing:defer:))
        typealias Create = @convention(c) (Unmanaged<NSWindow>, Selector, NSRect, UInt, UInt, Bool) -> Unmanaged<NSWindow>?
        let made = unsafeBitCast(method(create), to: Create.self)
        replace(create, { window, frame, style, backing, late in
            let window = made(window, create, frame, style, backing, late)
            if let one = window?.takeUnretainedValue() {
                setAlpha(one, alpha, 0)
                one.ignoresMouseEvents = true
                one.animationBehavior = .none
            }
            return window
        } as @convention(block) (Unmanaged<NSWindow>, NSRect, UInt, UInt, Bool) -> Unmanaged<NSWindow>?)
    }

    private static func noActivation() {
        replace(#selector(NSApplication.activate as (NSApplication) -> () -> Void), { _ in } as @convention(block) (NSApplication) -> Void, of: NSApplication.self)
        replace(#selector(NSApplication.activate(ignoringOtherApps:)), { _, _ in } as @convention(block) (NSApplication, Bool) -> Void, of: NSApplication.self)
        let policy = #selector(NSApplication.setActivationPolicy)
        typealias SetPolicy = @convention(c) (NSApplication, Selector, Int) -> Bool
        let setPolicy = unsafeBitCast(method(policy, of: NSApplication.self), to: SetPolicy.self)
        replace(policy, { app, _ in setPolicy(app, policy, NSApplication.ActivationPolicy.prohibited.rawValue) } as @convention(block) (NSApplication, Int) -> Bool, of: NSApplication.self)
    }

    private static func method(_ name: Selector, of type: AnyClass = NSWindow.self) -> IMP {
        guard let found = class_getMethodImplementation(type, name) else { fail("\(name) is missing") }
        return found
    }

    private static func replace(_ name: Selector, _ block: Any, of type: AnyClass = NSWindow.self) {
        guard let found = class_getInstanceMethod(type, name) else { fail("\(name) is missing") }
        method_setImplementation(found, imp_implementationWithBlock(block))
    }
}
#endif
