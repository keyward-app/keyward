import AppIntents
import KeywardKit
import SwiftUI

/// Held, not tapped: one move, and a pocket does not do it.
struct WipeButton: View {
    @Environment(AppModel.self) private var model
    @State private var holding = false
    @State private var asking = false
    private let seconds = 1.5

    var body: some View {
        Label(holding ? "Keep holding…" : "Hold to erase everything", image: "flame")
            .fontWeight(.semibold).foregroundStyle(Theme.rose)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(alignment: .leading) {
                GeometryReader { box in
                    Theme.rose.opacity(0.26).frame(width: holding ? box.size.width : 0)
                        .animation(holding ? .linear(duration: seconds) : .easeOut(duration: 0.15), value: holding)
                }
            }
            .background(Theme.wrong).clipShape(.capsule).contentShape(.capsule)
            .onLongPressGesture(minimumDuration: seconds, maximumDistance: 60) { Task { await model.wipe() } } onPressingChanged: { holding = $0 }
            .sensoryFeedback(.warning, trigger: holding) { _, now in now }
            .accessibilityElement(children: .ignore).accessibilityLabel(Text("Erase everything")).accessibilityAddTraits(.isButton)
            .accessibilityAction { asking = true }
            .alert("Erase every account from this phone?", isPresented: $asking) {
                Button("Erase everything", role: .destructive) { Task { await model.wipe() } }
                Button("Cancel", role: .cancel) {}
            }
    }
}

struct TrapSettings: View {
    @AppStorage("trap", store: Shared.defaults) private var trap = false
    @Environment(AppModel.self) private var model
    @State private var settingUp = false
    @State private var asking = false
    @State private var code = ""
    @State private var next = Step.fill
    @State private var copying = false

    private enum Step { case fill, copy }

    var body: some View {
        Panels {
            Section {
                Toggle(isOn: Binding { trap && !model.inDecoy } set: { if $0 { settingUp = true } else { trap = false; model.dropDecoy() } }) { Label("Trap mode", image: "theatermasks") }.disabled(model.inDecoy)
            } footer: { Text("For a phone in the wrong hands: whoever tries to get in erases everything without knowing it.") }
            if trap, !model.inDecoy {
                Section {
                    Button { start(.fill) } label: { Label("Open the false vault", image: "square.and.pencil") }
                    Button { start(.copy) } label: { Label("Copy from my vault", image: "doc.on.doc") }
                } footer: { Text("It opens instead of the real one after the erase code. While it is empty, the sign-in screen appears instead. To come back, repeat your taps on the round picture in Settings, or lock the app.") }
                TrapOptions()
                Section { Button { settingUp = true } label: { Label("Change the erase code", image: "key") } }
            }
            Section { WipeButton().bare() } footer: {
                Text("Every account, key and setting leaves this phone at once. The vaults stay on their servers. To come back you need the master password and the second step, so keep them outside keyward too.")
            }
        }
        .page().spokenTitle("Trap mode").navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $settingUp) { NavigationStack { TrapSetup() } }
        .sheet(isPresented: $copying) { NavigationStack { CopyToFalse(items: model.items) } }
        .alert("Erase code", isPresented: $asking) {
            SecureField("Erase code", text: $code)
            Button("Open") { let typed = code; code = ""; open(typed) }
            Button("Cancel", role: .cancel) { code = "" }
        } message: { Text("Here it only opens the false vault and erases nothing.") }
    }

    private func start(_ step: Step) {
        next = step
        if model.decoyIsOpen { go() } else { asking = true }
    }

    private func go() {
        if next == .copy { copying = true; return }
        Task { do { try await model.enterDecoy() } catch { model.problem = describe(error) } }
    }

    private func open(_ code: String) {
        Task {
            do { try await model.openDecoy(code: code); go() }
            catch APIError.badPassword { model.problem = String(spoken: "This is not the erase code.") }
            catch { model.problem = describe(error) }
        }
    }
}

private struct CopyToFalse: View {
    let items: [Item]
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: Set<String> = []
    @State private var busy = false
    @State private var asking: (() -> Void)?

    var body: some View {
        Panels {
            Section {
                ForEach(items) { item in
                    Button { if chosen.remove(item.id) == nil { chosen.insert(item.id) } } label: {
                        HStack(spacing: 12) {
                            Image(decorative: chosen.contains(item.id) ? "checkmark.circle.fill" : "circle").foregroundStyle(Theme.accent)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(verbatim: item.name).foregroundStyle(.primary).lineLimit(1)
                                if !item.subtitle.isEmpty { Text(verbatim: item.subtitle).font(.kwSmall).foregroundStyle(.secondary).lineLimit(1) }
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(Press()).accessibilityAddTraits(chosen.contains(item.id) ? .isSelected : [])
                }
            } header: {
                Button(chosen.count == items.count ? "Select none" : "Select all") { chosen = chosen.count == items.count ? [] : Set(items.map(\.id)) }
            } footer: { Text("Copies are real passwords: whoever opens the false vault can use them. Later changes in one vault never reach the other.") }
        }
        .page().spokenTitle("Copy from my vault").navigationBarTitleDisplayMode(.inline)
        .bar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Copy") {
                    let picked = items.filter { chosen.contains($0.id) }
                    // The false vault opens with the erase code, which whoever sits here may have set a minute ago.
                    let asked = { model.secret(strict: true) { copy(picked) } }
                    if model.coversSecrets, picked.contains(where: \.needsReprompt) { asking = asked } else { asked() }
                }
                .disabled(busy || chosen.isEmpty)
            }
        }
        .asksPassword($asking)
    }

    private func copy(_ picked: [Item]) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do { try await model.copyToDecoy(picked) } catch { model.problem = describe(error) }
            dismiss()
        }
    }
}

/// Reads taps and holds as "." and "-".
private struct Beats: ViewModifier {
    let beat: (String) -> Void

    func body(content: Content) -> some View {
        content.gesture(LongPressGesture(minimumDuration: 0.5).onEnded { _ in beat("-") }.exclusively(before: TapGesture().onEnded { beat(".") }))
    }
}

/// On the picture in Settings. Shows no sign of itself, right or wrong.
struct WayOut: ViewModifier {
    @Environment(AppModel.self) private var model
    @State private var typed = ""
    @State private var last = Date.distantPast

    func body(content: Content) -> some View {
        content.modifier(Beats { beat in
            guard model.inDecoy else { return }
            typed = (Date.now.timeIntervalSince(last) > 2 ? "" : typed) + beat
            last = .now
            if let way = try? Wipe.way(), typed == way { Task { await model.leaveDecoy() } }
        })
    }
}

private struct TrapOptions: View {
    @AppStorage("wipeAfter", store: Shared.defaults) private var after = 10
    @AppStorage("trapPINs", store: Shared.defaults) private var pins = false
    @AppStorage("trapLink", store: Shared.defaults) private var link = false
    @AppStorage("wipeOnLock", store: Shared.defaults) private var onLock = true
    @AppStorage("wipeByShortcut", store: Shared.defaults) private var byShortcut = false

    var body: some View {
        Section {
            Picker(selection: $after) {
                Text("Never").tag(0)
                Text(verbatim: "3").tag(3)
                Text(verbatim: "5").tag(5)
                Text(verbatim: "10").tag(10)
                Text(verbatim: "20").tag(20)
            } label: { Label("After wrong tries", image: "exclamationmark.lock") }
            Toggle(isOn: $pins) { Label("Obvious PINs erase", image: "circle.grid.3x3") }
            Toggle(isOn: $link) { Label("Bait on the lock screen", image: "questionmark.circle") }
        } footer: { Text("Obvious PINs are 123456, 000000 and the like. The bait is a “Forgot the password?” button: a tap on it erases everything, so do not tap it yourself.") }
        Section {
            Toggle(isOn: $onLock) { Label("Erase button on the lock screen", image: "flame") }
            Toggle(isOn: $byShortcut) { Label("By a gesture", image: "hand.tap") }
        } footer: {
            Text("Make a shortcut with the action “Erase keyward”, then give it to the Action button, or to a tap on the back of the phone: Settings, Accessibility, Touch, Back Tap. It erases without asking.")
        }
    }
}

/// The mode turns on only from here, with a code and with the way back understood.
private struct TrapSetup: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage("trap", store: Shared.defaults) private var trap = false
    @AppStorage("wipeAfter", store: Shared.defaults) private var after = 10
    @State private var email = ""
    @State private var old = ""
    @State private var code = ""
    @State private var again = ""
    @State private var understood = false
    @State private var way = ""
    @State private var busy = false
    @State private var failure: Failure?

    var body: some View {
        Panels {
            Section {
                if trap { SecureField("Current erase code", text: $old).textContentType(.oneTimeCode) }
                SecureField(trap ? "New erase code" : "Erase code", text: $code).textContentType(.oneTimeCode)
                SecureField("Once more", text: $again).textContentType(.oneTimeCode)
            } header: { Text("Erase code") } footer: {
                Text("If you are forced to open the vault, type or name this code instead of the PIN or password. The real vaults are erased without a word, and the false one opens. If your PIN has 6 digits, make this 6 digits too, so that it looks the same.")
            }
            if !trap {
                Section {
                    TextField("Email", text: $email).keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                } header: { Text("False vault") } footer: { Text("The address it shows. You will fill it right after this.") }
                Section {
                    HStack {
                        Text(verbatim: way.isEmpty ? " " : way.map { $0 == "." ? "●" : "▬" }.joined(separator: " ")).font(.kwSub).lineLimit(1).minimumScaleFactor(0.4)
                            .frame(maxWidth: .infinity, minHeight: 72).background(Theme.fill, in: .rect(cornerRadius: Theme.control)).contentShape(.rect)
                            .modifier(Beats { if way.count < 12 { way += $0 } })
                            .accessibilityElement(children: .ignore).accessibilityLabel(Text("Taps and holds")).accessibilityValue(Text(verbatim: "\(way.count)"))
                        Button { way = "" } label: { Image("xmark.circle.fill").frame(width: 44, height: 44) }
                            .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel(Text("Remove")).disabled(way.isEmpty)
                    }
                } header: { Text("The way out of the false vault") } footer: { Text("Tap and hold here in your own order, at least 4 times. Repeat it on the round picture in Settings to come back.") }
                TrapOptions()
                Section { Toggle("I know my master password and can pass the second step without this phone", isOn: $understood) }
            }
            if let failure { Section { FailureCard(failure: failure).bare() } }
        }
        .onAppear { if email.isEmpty { email = model.account?.email ?? "" } }
        .page().spokenTitle(trap ? "Erase code" : "Trap mode").navigationBarTitleDisplayMode(.inline)
        .bar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(trap ? "Save" : "Turn on", action: save).disabled(busy || code.isEmpty || again.isEmpty || (trap ? old.isEmpty : !understood || email.isEmpty || way.count < 4))
            }
        }
    }

    private func save() {
        func say(_ text: String) { failure = Failure(title: text, text: "") }
        guard code.count >= 6 else { return say(String(spoken: "The erase code needs at least 6 characters.")) }
        guard code == again else { return say(String(spoken: "The codes do not match.")) }
        busy = true
        Task {
            defer { busy = false }
            do {
                guard try await trap ? model.changeDecoy(from: old, to: code) : model.makeDecoy(email: email, code: code) else { return say(String(spoken: "This already opens a vault. Choose another code.")) }
                if !trap { try Wipe.setWay(way) }
                // Written out: the defaults the screen shows are not in the store until touched.
                Shared.defaults.set(after, forKey: "wipeAfter")
                trap = true
                dismiss()
            } catch APIError.badPassword { say(String(spoken: "This is not the erase code.")) } catch { failure = Failure(error) }
        }
    }
}

struct WipeIntent: AppIntent {
    static let title: LocalizedStringResource = "Erase keyward"
    static let description = IntentDescription("Removes every account and key from this phone, without asking.")
    static let authenticationPolicy = IntentAuthenticationPolicy.alwaysAllowed
    static let openAppWhenRun = false

    struct Off: Error, CustomLocalizedStringResourceConvertible {
        var localizedStringResource: LocalizedStringResource { "Turn on “By a gesture” in keyward first." }
    }

    func perform() async throws -> some IntentResult {
        guard Wipe.armed, Shared.defaults.bool(forKey: "wipeByShortcut") else { throw Off() }
        try await Wipe.run()
        return .result()
    }
}
