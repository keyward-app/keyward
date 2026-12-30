import KeywardKit
import SwiftUI

/// The menu bar. Its items are views, which a change of the model surely draws again: "Lock now" is not to stay grey over an open vault.
@MainActor struct DeskCommands {
    let model: AppModel
    let desk: Desk

    @CommandsBuilder var body: some Commands {
        CommandGroup(replacing: .newItem) { DeskMenu(part: .new, model: model, desk: desk) }
        CommandGroup(replacing: .appSettings) { DeskMenu(part: .settings, model: model, desk: desk) }
        CommandGroup(after: .appSettings) { DeskMenu(part: .lock, model: model, desk: desk) }
        CommandGroup(after: .pasteboard) { DeskMenu(part: .copy, model: model, desk: desk) }
    }
}

/// What needs an open vault or a chosen item is grey without one.
private struct DeskMenu: View {
    enum Part { case new, settings, lock, copy }

    let part: Part
    @Bindable var model: AppModel
    @Bindable var desk: Desk

    private var open: Bool { model.phase == .unlocked }
    private var item: Item? { open ? desk.item.flatMap { id in model.items.first { $0.id == id } } : nil }
    /// Of a guarded item nothing is copied past its question: that is asked on its card.
    private var free: Item? { item.flatMap { $0.needsReprompt ? nil : $0 } }

    var body: some View {
        switch part {
        case .new:
            Menu(String(spoken: "New item")) {
                ForEach(ItemKind.allCases, id: \.self) { kind in
                    Button(kind.single) { desk.add(kind, model) }.keyboardShortcut(kind == .login ? KeyboardShortcut("n") : nil)
                }
            }
            .disabled(!open)
        case .settings:
            Button(String(spoken: "Settings") + "…") { desk.section = .settings }.keyboardShortcut(",").disabled(!open)
        case .lock:
            Button(String(spoken: "Lock now")) { Task { await model.lockByHand() } }.keyboardShortcut("l").disabled(!open)
            Button(String(spoken: "Lock with the keyward service")) {
                Task {
                    let plugins = desk.plugins
                    await model.lockByHand()
                    if let why = await plugins.session.appLocked(daemonToo: true) { model.problem = plugins.hub.say(why, of: "") }
                }
            }
            .keyboardShortcut("l", modifiers: [.command, .option]).disabled(!open || Demo.isOn || [.unknown, .absent].contains(desk.plugins.hub.state))
        case .copy:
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
