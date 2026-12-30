import AppKit
import KeywardDesk
import KeywardFill
import KeywardKit
import SwiftUI

/// Filling into other applications: the shortcut, the panel over the application in front, and what is typed there.
@MainActor @Observable final class Filler {
    private(set) var flow = FillFlow()
    var picker: FillPicker?
    /// Off: no shortcut is taken from the other applications.
    private(set) var isOn: Bool
    private(set) var key: HotKey
    /// Why the shortcut does not work now.
    private(set) var conflict: HotKeyError?
    private(set) var isRecording = false
    /// The last keys pressed for the new shortcut would take one that everybody uses.
    private(set) var isPoorKey = false

    @ObservationIgnored let model: AppModel
    @ObservationIgnored private let engine = FillEngine()
    @ObservationIgnored private let hotKey = FillHotKey()
    @ObservationIgnored let permission = FillPermission()
    @ObservationIgnored private lazy var panel = FillPanel(filler: self)
    @ObservationIgnored private lazy var notice = FillNotice()
    @ObservationIgnored private var recorder: Any?
    /// The system asks for a finger in a window of its own, which takes the keyboard from the panel.
    @ObservationIgnored var asksFinger = false

    init(_ model: AppModel) {
        self.model = model
        isOn = Shared.defaults.object(forKey: "fill") as? Bool ?? true
        key = Shared.defaults.string(forKey: "fillKey").flatMap(HotKey.init(stored:)) ?? .fill
    }

    // MARK: The shortcut

    /// The demo takes no shortcut unless told to: the one in daily use belongs to the real keyward.
    func register() {
        hotKey.unregister()
        conflict = nil
        guard isOn, !isRecording, !Demo.isOn || Demo.takesHotKey else { return }
        do { try hotKey.register(key) { [weak self] in self?.press() } } catch { conflict = error }
    }

    func turn(_ on: Bool) {
        isOn = on
        Shared.defaults.set(on, forKey: "fill")
        register()
    }

    func use(_ key: HotKey) {
        self.key = key
        Shared.defaults.set(key.stored, forKey: "fillKey")
        stopRecording()
    }

    /// The old shortcut is let go meanwhile, or pressing it again would open the panel.
    func record() {
        guard recorder == nil else { return stopRecording() }
        (isRecording, isPoorKey) = (true, false)
        register()
        recorder = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            let held = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if event.keyCode == 53, held.isEmpty { stopRecording(); return nil }
            let key = HotKey(keyCode: UInt32(event.keyCode), HotKey.Modifiers(held))
            if key.isUsable { use(key) } else { isPoorKey = true }
            return nil
        }
    }

    func stopRecording() {
        recorder.map(NSEvent.removeMonitor)
        recorder = nil
        (isRecording, isPoorKey) = (false, false)
        register()
    }

    // MARK: A fill

    private var vault: FillFlow.Vault {
        switch model.phase {
        case .signedOut: .signedOut
        case .locked: .locked
        case .unlocked: .open
        }
    }

    /// `asked`: from the menu, where a press that leads nowhere has to be answered.
    func press(asked: Bool = false) {
        if flow.isShown { return close() }
        Task {
            // Before anything of ours is on the screen.
            guard let context = await engine.pressed() else {
                if asked, !flow.isShown { notice.show(FillError.noTarget) }
                return
            }
            open(context, hasAccess: permission.isGranted)
        }
    }

    private func open(_ context: FillContext, hasAccess: Bool) {
        guard flow.pressed(context, vault: vault, hasAccess: hasAccess) else { return }
        notice.hide()
        refresh()
        panel.show()
    }

    /// The vault was opened, closed or changed while the panel is there.
    func vaultChanged() {
        guard flow.isShown else { return }
        flow.vaultChanged(vault)
        refresh()
    }

    private func refresh() {
        guard vault == .open, let context = flow.context else { picker = nil; return }
        let items = model.byUse(model.items)
        if picker?.context == context { picker?.take(items) } else { picker = FillPicker(context, items: items) }
    }

    func pick() {
        guard let picker, let item = picker.item, let mode = picker.mode else { return }
        carryOut(flow.pick(item, mode))
    }

    func confirmStranger() { carryOut(flow.strangerConfirmed()) }

    func check(password: String) async throws {
        guard let vault = model.vault, case .password(let pick) = flow.phase else { throw VaultError.locked }
        try await SecretGate.shared.checkInPanel(opensPause: !pick.isGuarded) { try await vault.check(password: password) }
        carryOut(flow.passwordAccepted())
    }

    func back() {
        flow.back()
        if !flow.isShown { gone() }
    }

    func close() {
        guard flow.isShown, !asksFinger else { return }
        flow.close()
        if !flow.isShown { gone() }
    }

    func keepKeyboard() { panel.makeKey() }

    /// Allowed in System Settings, whose window takes the place of the panel.
    func allow() {
        close()
        permission.request()
    }

    private func carryOut(_ effect: FillFlow.Effect) {
        switch effect {
        case .none: break
        case .tell(let error, _):
            notice.show(error)
            gone()
        case .type(let pick, let confirmed):
            guard let context = flow.context, let item = model.items.first(where: { $0.id == pick.itemID }) else { return end(.noSuchField) }
            Task {
                if !confirmed, pick.mode.isSecret, SecretGate.shared.asks(model) {
                    let answer = await finger()
                    if answer == .needsPassword { return end(.needsReprompt) }
                    guard answer == .yes else {
                        flow.declined()
                        // It may have been locked under the question.
                        return vaultChanged()
                    }
                }
                do throws(FillError) {
                    let values = try FillValues(item, pick.mode, confirmed: confirmed)
                    try await engine.fill(values, into: context) {
                        flow.hidden()
                        panel.hide()
                    }
                    model.noteOpened(pick.itemID)
                    end(nil)
                } catch { end(error) }
            }
        }
    }

    private func finger() async -> SecretCheck.Answer {
        asksFinger = true
        defer {
            asksFinger = false
            keepKeyboard()
        }
        return await SecretGate.shared.askFinger(model)
    }

    private func end(_ error: FillError?) {
        carryOut(flow.finished(error))
        if !flow.isShown { gone() }
    }

    /// Nothing of the vault stays behind the panel. Opened in it, the vault closes as it does when its window is left.
    private func gone() {
        panel.hide()
        picker = nil
        if !NSApp.isActive { Task { await model.left() } }
    }

    #if DEBUG
    /// The panel with an invented page in front, in the state asked for.
    func demo(_ state: String) {
        let github = FillContext.demo(app: "Safari", url: "https://github.com/login", kind: .username, isLogin: true)
        switch state {
        case "notice": notice.show(FillError.targetChanged)
        case "noaccess": open(github, hasAccess: false)
        default:
            open(github, hasAccess: true)
            guard state != "pick", state != "locked" else { return }
            if state == "search" { picker?.query = "anna"; picker?.step(2); return }
            picker?.choose(model.items.first { $0.name == (state == "password" ? "GitHub" : state == "guarded" ? "Booking" : "Netflix") }?.id)
            if state == "guarded" || state == "stranger" { pick() }
            // A real one would start typing here.
            if state == "guarded" { confirmStranger() }
        }
    }

    var shownWindow: NSWindow? { flow.isShown ? panel : notice.isVisible ? notice : nil }
    #endif
}

private extension HotKey.Modifiers {
    init(_ flags: NSEvent.ModifierFlags) {
        self = []
        for (flag, own) in [(NSEvent.ModifierFlags.command, HotKey.Modifiers.command), (.option, .option), (.control, .control), (.shift, .shift)] where flags.contains(flag) { insert(own) }
    }
}
