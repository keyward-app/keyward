import KeywardDesk
import KeywardKit
import LocalAuthentication
import SwiftUI

extension AppModel {
    /// Codes and notes, plain to see otherwise, are covered until they are asked for.
    var coversSecrets: Bool { SecretGate.shared.rule(self).isOn }
    /// The way of every secret to a person. `strict`: the pause does not count.
    func secret(strict: Bool = false, _ work: @escaping () -> Void) { SecretGate.shared.pass(self, strict: strict, work) }
    /// For what the master password has just been typed for: one secret is not asked about twice.
    func withoutAsking(_ work: () -> Void) { SecretGate.shared.spare(work) }

    /// Before the vault is shown: takes over what it was protected with elsewhere, once, and only where nothing was ever set in it.
    func takeSecretRule() async {
        guard let vault, let account else { return }
        let isDecoy = inDecoy, plain = Shared.key("secretRule", slot), carried = Shared.defaults.object(forKey: plain)
        do {
            if await vault.secretRule == nil {
                var kept = Shared.keptRules
                if !isDecoy, let rule = kept.take(for: account) {
                    try await vault.setSecretRule(sealed: rule)
                    Shared.keptRules = kept
                } else if let rule = SecretRule.carried(carried, over: nil) { try await vault.setSecretRule(rule.stored) }
            }
            if carried != nil { Shared.defaults.removeObject(forKey: plain) }
        } catch { problem = describe(error) }
    }
}

/// Asks for a finger, or for the master password where there is none, before a secret is shown, copied or typed. One for the app.
@MainActor @Observable final class SecretGate {
    static let shared = SecretGate()

    /// What is asked and what an answer is worth; here is only how it is asked.
    @ObservationIgnored private let check = SecretCheck()
    /// The system asks in a window of its own, and keyward is not in front meanwhile: that is not leaving it.
    @ObservationIgnored private(set) var asksFinger = false
    @ObservationIgnored private var finger: LAContext?
    @ObservationIgnored private let password = OpenQuestion()
    /// What a person has moved on the screen goes back when it was not confirmed, though the rule is as it was.
    private var changes = 0

    /// It comes with the contents of the vault. Without them nothing is known, and that is not "off".
    func rule(_ model: AppModel) -> SecretRule {
        _ = changes
        return model.snapshot.map { SecretRule(stored: $0.secretRule) } ?? .strictest
    }

    func asks(_ model: AppModel, strict: Bool = false) -> Bool { check.asks(rule(model), strict: strict) }

    func pass(_ model: AppModel, strict: Bool, _ work: @escaping () -> Void) {
        // A refusal is drawn too: a list of choices may already show the one that was not made.
        check.pass(rule(model), strict: strict, ways(model), refused: { self.changes += 1 }, work)
    }

    func spare(_ work: () -> Void) { check.spare(work) }

    func change(_ model: AppModel, _ edit: (inout SecretRule) -> Void) async {
        let vault = model.vault, old = rule(model)
        var new = old
        edit(&new)
        // Drawn again also when it stays as it was: the switch has moved already.
        defer { changes += 1 }
        guard let vault, await check.allows(new, insteadOf: old, ways(model)) else { return }
        do { try await model.write(in: vault) { try await $0.setSecretRule(new.stored) } } catch { model.problem = describe(error) }
        // A longer one does not bring back a pause that was over.
        check.end()
    }

    /// The vault was locked or another one is taken: a question on the screen goes too.
    func end() {
        check.end()
        finger?.invalidate()
        password.cancel()
    }

    // MARK: The question

    private func ways(_ model: AppModel) -> SecretCheck.Ways {
        let host = Self.front
        return .init { await self.readFinger(model, weakens: $0) } password: { weakens in
            guard let vault = model.vault, let host else { return false }
            return await self.askPassword(over: host, weakens: weakens) { try await vault.check(password: $0) }
        }
    }

    func askFinger(_ model: AppModel) async -> SecretCheck.Answer { await check.askFinger(ways(model)) }

    private func readFinger(_ model: AppModel, weakens: Bool) async -> SecretCheck.Answer {
        guard !Demo.isOn, Shared.biometry()?.ready == true else { return .needsPassword }
        let wasActive = NSApp.isActive, context = LAContext()
        context.localizedFallbackTitle = String(spoken: "Master password")
        (asksFinger, finger) = (true, context)
        defer {
            (asksFinger, finger) = (false, nil)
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
            return try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: why) ? .yes : .no
        } catch LAError.userCancel, LAError.appCancel, LAError.systemCancel { return .no } catch { return .needsPassword }
    }

    /// The panel of filling has a field of its own for the master password.
    func checkInPanel(opensPause: Bool, _ check: () async throws -> Void) async throws {
        guard try await self.check.checkInPanel(opensPause: opensPause, check) else { throw VaultError.locked }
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
        let rule = gate.rule(model)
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
