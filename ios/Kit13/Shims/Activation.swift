import AppKit

/// Before macOS 14 nothing is yielded: an application comes to the front when that is asked for so, whoever is there.
extension NSApplication {
    func yieldActivation(to app: NSRunningApplication) { app.activate(options: .activateIgnoringOtherApps) }
}
