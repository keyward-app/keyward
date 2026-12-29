import KeywardDesk
import KeywardKit
import LocalAuthentication
import SwiftUI

extension AppModel {
    /// Codes and notes, plain to see otherwise, are covered until they are asked for.
    var coversSecrets: Bool { SecretGate.shared.rule(slot).isOn }
    /// The way of every secret to a person. `strict`: the pause does not count.
    func secret(strict: Bool = false, _ work: @escaping () -> Void) { SecretGate.shared.pass(self, strict: strict, work) }
    /// For what the master password has just been typed for: one secret is not asked about twice.
    func withoutAsking(_ work: () -> Void) { SecretGate.shared.spare(work) }
}

extension Shared {
    static func secretRule(_ slot: String) -> SecretRule { SecretRule(stored: defaults.object(forKey: key("secretRule", slot))) }
}

/// Asks for a finger, or for the master password where there is none, before a secret is shown, copied or typed. One for the app.
@MainActor @Observable final class SecretGate {
    static let shared = SecretGate()
    enum Answer { case yes, no, needsPassword }

    @ObservationIgnored private var pause = SecretPause()
    @ObservationIgnored private var isAsking = false
    @ObservationIgnored private var isSpared = false
    /// The system asks in a window of its own, and keyward is not in front meanwhile: that is not leaving it.
    @ObservationIgnored private(set) var asksFinger = false
    @ObservationIgnored private var finger: LAContext?
    @ObservationIgnored private let password = OpenQuestion()
    /// The rules themselves are in the defaults, which tell nobody of a change.
    private var changes = 0

    func rule(_ slot: String) -> SecretRule {
        _ = changes
        return Shared.secretRule(slot)
    }

    func asks(_ model: AppModel, strict: Bool = false) -> Bool { !isSpared && pause.asks(rule(model.slot), strict: strict) }

    func pass(_ model: AppModel, strict: Bool, _ work: @escaping () -> Void) {
        guard asks(model, strict: strict) else { return work() }
        // A refusal is drawn too: a list of choices may already show the one that was not made.
        Task { if await confirm(model, opensPause: !strict) { work() } else { changes += 1 } }
    }

    func spare(_ work: () -> Void) {
        isSpared = true
        defer { isSpared = false }
        work()
    }

    /// What makes it weaker is confirmed first, whatever the pause.
    func change(_ model: AppModel, _ edit: (inout SecretRule) -> Void) async {
        let slot = model.slot, old = rule(slot)
        var new = old
        edit(&new)
        // Drawn again also when it stays as it was: the switch has moved already.
        defer { changes += 1 }
        if new.weakens(old) { guard await confirm(model, opensPause: false, weakens: true) else { return } }
        Shared.defaults.set(new.stored, forKey: Shared.key("secretRule", slot))
        // A longer one does not bring back a pause that was over.
        pause.end()
    }

    /// The vault was locked or another one is taken: nothing confirmed before counts, and a question on the screen goes.
    func end() {
        pause.end()
        finger?.invalidate()
        password.cancel()
    }

    // MARK: The question

    private func confirm(_ model: AppModel, opensPause: Bool, weakens: Bool = false) async -> Bool {
        guard !isAsking else { return false }
        let question = pause.question, host = Self.front
        switch await askFinger(model, opensPause: opensPause, weakens: weakens) {
        case .yes: return true
        case .no: return false
        case .needsPassword:
            guard question == pause.question, let vault = model.vault, let host else { return false }
            isAsking = true
            defer { isAsking = false }
            guard await askPassword(over: host, weakens: weakens, check: { try await vault.check(password: $0) }) else { return false }
            return pause.confirmed(question, opensPause: opensPause)
        }
    }

    func askFinger(_ model: AppModel, opensPause: Bool = true, weakens: Bool = false) async -> Answer {
        guard !isAsking else { return .no }
        guard !Demo.isOn, Shared.biometry()?.ready == true else { return .needsPassword }
        let question = pause.question, wasActive = NSApp.isActive, context = LAContext()
        context.localizedFallbackTitle = String(spoken: "Master password")
        (isAsking, asksFinger, finger) = (true, true, context)
        defer {
            (isAsking, asksFinger, finger) = (false, false, nil)
            // Whoever went to another program meanwhile has left keyward after all.
            if wasActive {
                Task {
                    try? await Task.sleep(for: .milliseconds(500))
                    if !NSApp.isActive { await model.left() }
                }
            }
        }
        let why = weakens ? String(spoken: "weaken the protection of your secrets") : String(spoken: "show, copy or fill in a secret")
        do {
            guard try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: why) else { return .no }
        } catch LAError.userCancel, LAError.appCancel, LAError.systemCancel { return .no } catch { return question == pause.question ? .needsPassword : .no }
        return pause.confirmed(question, opensPause: opensPause) ? .yes : .no
    }

    /// The panel of filling has a field of its own for the master password.
    func checkInPanel(opensPause: Bool, _ check: () async throws -> Void) async throws {
        let question = pause.question
        try await check()
        guard pause.confirmed(question, opensPause: opensPause) else { throw VaultError.locked }
    }

    /// The window a person looks at, with whatever lies over it.
    private static var front: NSWindow? {
        var window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible && MainWindow.isMain($0) }
        while let above = window?.attachedSheet { window = above }
        return window
    }

    /// A window and no view: it has to come over the sheets too, and be asked for from the menu bar.
    private func askPassword(over host: NSWindow, weakens: Bool, check: @escaping (String) async throws -> Void) async -> Bool {
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 330), styleMask: [.titled], backing: .buffered, defer: true)
        sheet.isReleasedWhenClosed = false
        follow(appearanceOf: sheet)
        ScreenPictures.apply(to: sheet)
        // A window that goes takes its sheets along and tells nobody but the sheet itself, not even its handler.
        var gone: NSKeyValueObservation?
        let confirmed = await password.ask { [password] number in
            sheet.contentView = NSHostingView(rootView: SecretQuestion(weakens: weakens, check: check) { password.answer($0, to: number) }.background { Theme.back.ignoresSafeArea() }.ours())
            NSApp.activate()
            host.beginSheet(sheet) { _ in password.answer(false, to: number) }
            gone = sheet.observe(\.isVisible) { sheet, _ in MainActor.assumeIsolated { if !sheet.isVisible { password.answer(false, to: number) } } }
        }
        gone?.invalidate()
        sheet.sheetParent?.endSheet(sheet)
        return confirmed
    }
}

private struct SecretQuestion: View {
    let weakens: Bool
    let check: (String) async throws -> Void
    let end: (Bool) -> Void
    @State private var typed = ""
    @State private var busy = false
    @State private var failure: String?
    @FocusState private var focused: Bool

    var body: some View {
        Ask(icon: "lock", title: Text("Confirm that it is you"), words: weakens ? Text("Your secrets will be protected less than now.") : Text("You asked keyward to confirm every show and copy of a secret.")) {
            SecretLine(title: "Master password", text: $typed, wrong: failure != nil, focused: $focused, submit: confirm)
            ErrorLine(text: failure)
            PrimaryButton(title: "Continue", busy: busy, action: confirm).disabled(typed.isEmpty)
            Button { end(false) } label: { Text("Cancel").frame(maxWidth: .infinity, minHeight: 28) }.glassButton().keyboardShortcut(.cancelAction)
        }
        .frame(width: 400).onAppear { focused = true }
    }

    private func confirm() {
        guard !busy, !typed.isEmpty else { return }
        let password = typed
        (busy, failure) = (true, nil)
        Task {
            do {
                try await check(password)
                end(true)
            } catch {
                failure = error as? APIError == .badPassword ? String(spoken: "Wrong master password") : describe(error)
                focused = true
            }
            (typed, busy) = ("", false)
        }
    }
}

/// The rows of `UnlockingSettings` that only a Mac has.
struct SecretRows: View {
    @Environment(AppModel.self) private var model
    private var gate: SecretGate { .shared }

    var body: some View {
        let rule = gate.rule(model.slot)
        Section {
            Toggle(isOn: Binding { rule.isOn } set: { on in Task { await gate.change(model) { $0.isOn = on } } }) {
                Label("Confirm every show and copy", image: Shared.biometry()?.icon ?? "lock.shield")
            }
            if rule.isOn {
                Picker(selection: Binding { rule.pause } set: { pause in Task { await gate.change(model) { $0.pause = pause } } }) {
                    Text("Ask every time").tag(0)
                    Text("1 minute").tag(60)
                    Text("5 minutes").tag(300)
                    Text("15 minutes").tag(900)
                    Text("1 hour").tag(3600)
                } label: { Label("Do not ask again for", image: "timer") }
            }
        } footer: {
            Text("Touch ID, or the master password where it cannot be used, before a password, a code, a note or another secret is shown, copied or filled in. The time runs from the last confirmation and ends when the vault locks. A private SSH key is asked about every time.")
        }
    }
}
