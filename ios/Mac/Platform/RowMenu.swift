import AppKit
import SwiftUI

extension View {
    /// The menu of a right click on a row of a system list. `contextMenu` there makes the table draw a ring around the row in the
    /// colour of the system; this is the same menu of the system, asked for by the row itself.
    func rowMenu(@ViewBuilder _ items: () -> some View) -> some View { modifier(RowMenu(items: items())) }
}

private struct RowMenu<Items: View>: ViewModifier {
    let items: Items
    @Environment(\.self) private var all

    func body(content: Content) -> some View { content.overlay { Catcher(menu: AnyView(items.environment(\.self, all))) } }
}

private struct Catcher: NSViewRepresentable {
    let menu: AnyView

    func makeNSView(context _: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context _: Context) { view.content = menu }

    /// Is there only for a right click, or a click with Control; the rest goes to the row under it.
    final class Surface: NSView {
        var content = AnyView(EmptyView())

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent else { return nil }
            let asks = event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
            return asks ? super.hitTest(point) : nil
        }

        override func menu(for _: NSEvent) -> NSMenu? { NSHostingMenu(rootView: content) }
    }
}
