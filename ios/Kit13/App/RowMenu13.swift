import AppKit
import SwiftUI

extension View {
    /// `Mac/Platform/RowMenu` for macOS 13, which makes no menu of AppKit out of views: a view of its own over the row has the
    /// `contextMenu`, so that the table is still not the one asked and draws no ring.
    func rowMenu(@ViewBuilder _ items: () -> some View) -> some View { modifier(RowMenu(items: items())) }
}

private struct RowMenu<Items: View>: ViewModifier {
    let items: Items
    @Environment(\.self) private var all

    func body(content: Content) -> some View { content.overlay { Catcher(menu: AnyView(items.environment(\.self, all))) } }
}

private struct Catcher: NSViewRepresentable {
    let menu: AnyView

    func makeNSView(context _: Context) -> Surface { Surface(rootView: Self.face(menu)) }
    func updateNSView(_ view: Surface, context _: Context) { view.rootView = Self.face(menu) }

    private static func face(_ menu: AnyView) -> AnyView { AnyView(Color.clear.contentShape(.rect).contextMenu { menu }.accessibilityHidden(true)) }

    /// Is there only for a right click, or a click with Control; the rest goes to the row under it.
    final class Surface: NSHostingView<AnyView> {
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent else { return nil }
            let asks = event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
            return asks ? super.hitTest(point) : nil
        }
    }
}
