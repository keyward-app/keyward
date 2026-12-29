import KeywardKit
import SwiftUI

/// The menu bar. What needs an open vault or a chosen item is grey without one.
@MainActor struct DeskCommands {
    let model: AppModel
    let desk: Desk

    private var open: Bool { model.phase == .unlocked }
    private var item: Item? { open ? desk.item.flatMap { id in model.items.first { $0.id == id } } : nil }
    /// Of a guarded item nothing is copied past its question: that is asked on its card.
    private var free: Item? { item.flatMap { $0.needsReprompt ? nil : $0 } }

    @CommandsBuilder var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Menu(String(spoken: "New item")) {
                ForEach(ItemKind.allCases, id: \.self) { kind in
                    Button(kind.single) { desk.add(kind, model) }.keyboardShortcut(kind == .login ? KeyboardShortcut("n") : nil)
                }
            }
            .disabled(!open)
        }
        CommandGroup(replacing: .appSettings) {
            Button(String(spoken: "Settings") + "…") { desk.section = .settings }.keyboardShortcut(",").disabled(!open)
        }
        CommandGroup(after: .appSettings) {
            Button(String(spoken: "Lock now")) { Task { await model.lockByHand() } }.keyboardShortcut("l").disabled(!open)
            Button(String(spoken: "Lock with the keyward service")) {
                Task {
                    let plugins = desk.plugins
                    await model.lockByHand()
                    if let why = await plugins.session.appLocked(daemonToo: true) { model.problem = plugins.hub.say(why, of: "") }
                }
            }
            .keyboardShortcut("l", modifiers: [.command, .option]).disabled(!open || Demo.isOn || [.unknown, .absent].contains(desk.plugins.hub.state))
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            Button(String(spoken: "Copy username")) { free.map { Shared.copy($0.subtitle) } }.keyboardShortcut("b", modifiers: [.command, .shift])
                .disabled(free?.kind != .login || free?.subtitle.isEmpty != false)
            Button(String(spoken: "Copy password")) { password.map { text in model.secret { Shared.copy(text) } } }.keyboardShortcut("c", modifiers: [.command, .shift]).disabled(password == nil)
            Button(String(spoken: "Copy code")) { free?.totp.map { totp in model.secret { Shared.copy(totp.code()) } } }.keyboardShortcut("t", modifiers: [.command, .shift]).disabled(free?.totp == nil)
            Divider()
            Button(String(spoken: "Search")) { desk.find() }.keyboardShortcut("f").disabled(!open)
        }
    }

    private var password: String? {
        guard let free, free.canViewPassword, let value = free.value("password"), !value.isEmpty else { return nil }
        return value
    }
}
