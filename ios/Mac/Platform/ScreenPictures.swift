import AppKit

/// Asks macOS to leave the windows of this app out of pictures and recordings of the screen, unless the person allows them.
///
/// A request and no protection. Apple calls `NSWindow.SharingType.none` "a legacy constant that macOS no longer uses" and says not to
/// hide content with it; recorders built on ScreenCaptureKit are reported to show such windows since macOS 15. It still costs nothing
/// against what does heed it, and the setting says no more than that.
@MainActor enum ScreenPictures {
    static let key = "allowsCapture"

    /// The demo takes pictures of its own invented windows.
    static var isAllowed: Bool { Demo.isOn || Shared.defaults.bool(forKey: key) }

    /// To every window there is, and to each that comes: a sheet, an alert, the panel of filling.
    static func watch() {
        // The first comes as a window is put on the screen, the second before a sheet slides out, the last after every event.
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.willBeginSheetNotification, NSWindow.didBecomeKeyNotification, NSApplication.didUpdateNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in MainActor.assumeIsolated { apply() } }
        }
        apply()
    }

    static func apply() { for window in NSApp.windows { apply(to: window) } }

    /// For a window of our own making before it is first drawn.
    static func apply(to window: NSWindow) {
        let type: NSWindow.SharingType = isAllowed ? .readOnly : .none
        if window.sharingType != type { window.sharingType = type }
    }
}
