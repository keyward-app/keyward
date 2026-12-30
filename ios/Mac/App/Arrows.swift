import AppKit
import SwiftUI

/// The arrows walk the list of items from the search as well, but not from the sidebar, from under a sheet or out of a text being typed.
@MainActor enum Arrows {
    private static var monitor: Any?

    static func watch(_ model: AppModel, _ desk: Desk) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let by = event.keyCode == 125 ? 1 : event.keyCode == 126 ? -1 : 0
            guard by != 0, event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]), model.phase == .unlocked, !desk.sidebarHasFocus, desk.items(model) != nil,
                  let window = event.window, window.sheetParent == nil, window.attachedSheet == nil, !types(window.firstResponder) else { return event }
            withAnimation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .snappy(duration: 0.18)) { desk.step(by, model) }
            return nil
        }
    }

    private static func types(_ responder: NSResponder?) -> Bool {
        guard let text = responder as? NSTextView else { return false }
        return !(text.isFieldEditor && text.delegate is NSSearchField)
    }
}
