import KeywardDesk
import SwiftUI

/// The window of the vault, closed and opened again while the app stays in the menu bar.
@MainActor enum MainWindow {
    static let id = "main"
    /// The way to a window that is closed; a view of the app gives it.
    static var open: (() -> Void)?

    static func show() {
        NSApp.setActivationPolicy(.regular)
        open?()
        NSApp.activate()
    }

    static func isMain(_ window: NSWindow) -> Bool { !(window is NSPanel) && window.canBecomeMain }

    /// Without its window the app leaves the Dock, if there is another way back to it.
    static func closed() {
        guard Shared.staysInMenuBar else { return }
        NSApp.setActivationPolicy(.accessory)
        // The application of before gets the keyboard back, and the vault its time away.
        NSApp.hide(nil)
    }
}

extension Shared {
    static var staysInMenuBar: Bool { defaults.object(forKey: "menuBar") as? Bool ?? !Demo.isOn }
}

/// The menu under the sign of the brand.
struct MenuBarMenu: View {
    @Bindable var model: AppModel
    let desk: Desk
    let filler: Filler
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(String(spoken: "Open keyward")) { show() }
        Button(String(spoken: "Fill in the application in front") + (filler.isOn && filler.conflict == nil ? "  " + filler.key.text() : "")) { filler.press(asked: true) }
        Button(String(spoken: "Generate a password")) {
            show()
            desk.generates = true
        }
        Divider()
        Button(String(spoken: "Lock now")) { Task { await model.lockByHand() } }.disabled(model.phase != .unlocked)
        Button(String(spoken: "Quit keyward")) { NSApp.terminate(nil) }
    }

    private func show() {
        MainWindow.open = { openWindow(id: MainWindow.id) }
        MainWindow.show()
    }
}
