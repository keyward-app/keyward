import KeywardDesk
import KeywardFill
import KeywardKit
import SwiftUI

/// What the fill panel shows in each state.
struct FillView: View {
    @Environment(Filler.self) private var filler
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            switch filler.flow.phase {
            case .noAccess: noAccess
            case .signedOut: signedOut
            case .locked: FillUnlock()
            case .stranger(let pick): stranger(pick)
            case .password(let pick): FillPassword(pick: pick)
            case .idle, .picking, .typing: if let picker = filler.picker { FillList(picker: picker) }
            }
        }
        .floating().padding(14).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var noAccess: some View {
        Ask(icon: "exclamationmark.lock", title: FillError.noAccess.title.text, words: FillError.noAccess.text.text) {
            PrimaryButton(title: "Allow…") { filler.allow() }
        }
    }

    private var signedOut: some View {
        Ask(icon: "person", title: Text("Sign in to keyward first"), words: nil) {
            PrimaryButton(title: "Open keyward") { filler.close(); MainWindow.show() }
        }
    }

    private func stranger(_ pick: FillFlow.Pick) -> some View {
        let site = filler.flow.context?.domain
        return Ask(icon: "exclamationmark.shield.fill", alarming: true, title: Text("This item is for another site"),
                   words: site.map { Text("“\(pick.name)” is not saved for \($0). If the page is a forgery, it gets your password.") }
                       ?? Text("“\(pick.name)” cannot be compared with this page: the browser did not tell its address.")) {
            PrimaryButton(title: "Back to the list") { filler.back() }
            Button { filler.confirmStranger() } label: { Text("Type it anyway").foregroundStyle(Theme.rose).frame(maxWidth: .infinity, minHeight: 28) }
                .glassButton().help(Text(verbatim: "⌘↩"))
        }
    }
}

/// One question of the panel: a sign, the words and what to do.
struct Ask<Actions: View>: View {
    let icon: String
    var alarming = false
    let title: Text
    let words: Text?
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(spacing: 14) {
            Image(decorative: icon).font(.system(size: 22, weight: .medium)).foregroundStyle(alarming ? .white : Theme.secret).frame(width: 52, height: 52)
                .background(alarming ? Theme.danger : Theme.main, in: .circle)
            VStack(spacing: 6) {
                title.font(.kwLead.weight(.bold)).accessibilityAddTraits(.isHeader)
                words?.foregroundStyle(Theme.dim)
            }
            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 8) { actions }.frame(maxWidth: 320)
        }
        .padding(24).frame(maxWidth: .infinity)
    }
}

private struct FillPassword: View {
    let pick: FillFlow.Pick
    @Environment(Filler.self) private var filler
    @State private var typed = ""
    @State private var busy = false
    @State private var failure: String?
    @FocusState private var focused: Bool

    var body: some View {
        Ask(icon: "lock", title: Text(verbatim: pick.name), words: pick.isGuarded ? Text("This item asks for the password again.") : Text("You asked keyward to confirm every show and copy of a secret.")) {
            SecretLine(title: "Master password", text: $typed, wrong: failure != nil, focused: $focused, submit: check)
            ErrorLine(text: failure)
            PrimaryButton(title: "Fill", busy: busy, action: check).disabled(typed.isEmpty)
        }
        .onAppear { focused = true }
    }

    private func check() {
        guard !busy, !typed.isEmpty else { return }
        let password = typed
        (busy, failure) = (true, nil)
        Task {
            do { try await filler.check(password: password) } catch {
                failure = error as? APIError == .badPassword ? String(spoken: "Wrong master password") : describe(error)
                focused = true
            }
            (typed, busy) = ("", false)
        }
    }
}

private struct FillUnlock: View {
    @Environment(Filler.self) private var filler
    @Environment(AppModel.self) private var model
    @State private var typed = ""
    @State private var usesPassword = false
    @State private var busy = false
    @State private var failure: String?
    @FocusState private var focused: Bool

    private var pin: Bool { model.hasPIN && !usesPassword }

    var body: some View {
        Ask(icon: "lock", title: Text("Unlock to fill"), words: Text(verbatim: model.account?.email ?? "")) {
            SecretLine(title: pin ? "PIN" : "Master password", text: $typed, wrong: failure != nil, focused: $focused, submit: unlock).id(pin)
            ErrorLine(text: failure)
            PrimaryButton(title: "Unlock", busy: busy, action: unlock).disabled(typed.isEmpty)
            HStack {
                if let biometry = Shared.biometry(), model.biometricOn { Button { finger() } label: { Label(biometry.name, image: biometry.icon) } }
                Spacer(minLength: 0)
                if model.hasPIN { Button(usesPassword ? "Use PIN" : "Use password") { usesPassword.toggle(); typed = "" } }
            }
            .foregroundStyle(Theme.accent)
        }
        .onAppear {
            focused = true
            if !Demo.isOn, model.biometricOn, Shared.biometry()?.ready == true { finger() }
        }
        .onChange(of: pin) { focused = true }
    }

    private func unlock() {
        let secret = typed, pin = pin
        guard !busy, !secret.isEmpty else { return }
        run { if pin { try await model.unlock(pin: secret) } else { try await model.unlock(password: secret) } }
    }

    private func finger() {
        guard !busy else { return }
        filler.asksFinger = true
        run { try await model.unlockBiometric() }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        (busy, failure) = (true, nil)
        Task {
            do { try await work() } catch VaultError.keychain(errSecUserCanceled) {} catch {
                failure = error as? APIError == .badPassword ? String(spoken: "Wrong master password") : describe(error)
            }
            if filler.asksFinger {
                filler.asksFinger = false
                filler.keepKeyboard()
            }
            (typed, busy, focused) = ("", false, true)
        }
    }
}

/// A secret in one line. The ground tells of the focus.
struct SecretLine: View {
    let title: LocalizedStringKey
    @Binding var text: String
    let wrong: Bool
    var focused: FocusState<Bool>.Binding
    let submit: () -> Void

    var body: some View {
        SwiftUI.SecureField(title, text: $text, prompt: Text(title).foregroundStyle(Theme.dim)).focused(focused).onSubmit(submit).accessibilityLabel(Text(title))
            .padding(.horizontal, 14).frame(height: 38).background(wrong ? Theme.wrong : focused.wrappedValue ? Theme.text.opacity(0.12) : Theme.fill, in: .capsule)
            .contentShape(.capsule).onTapGesture { focused.wrappedValue = true }
    }
}

/// The items and what to type of the chosen one.
private struct FillList: View {
    let picker: FillPicker
    @Environment(Filler.self) private var filler

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(decorative: "text.cursor").foregroundStyle(Theme.accent)
                Text(verbatim: [picker.context.app, picker.context.domain].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · ")).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .font(.kwSecond).foregroundStyle(Theme.dim).padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 8)
            SearchField(text: Binding { picker.query } set: { filler.picker?.query = $0 }, takesFocus: true).padding(.horizontal, 12)
            if let failure = filler.flow.failure {
                VStack(alignment: .leading, spacing: 2) { ErrorLine(text: failure.title.said); failure.text.text.font(.kwSmall).foregroundStyle(Theme.dim) }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.top, 10)
            }
            if picker.rows.isEmpty {
                Text(picker.query.isEmpty ? "Nothing to fill with" : "Nothing found for “\(picker.query)”").foregroundStyle(Theme.dim).frame(maxWidth: .infinity).frame(height: 120)
            } else { rows }
            if picker.modes.count > 1 { modes }
        }
        .disabled(isTyping)
    }

    private var isTyping: Bool { if case .typing = filler.flow.phase { true } else { false } }

    private var rows: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if !picker.here.isEmpty { heading(picker.context.field?.kind == .card ? "For this card field" : "For this page") }
                    ForEach(picker.here) { row($0) }
                    if !picker.others.isEmpty {
                        if !picker.here.isEmpty { heading("Others").padding(.top, 8) }
                        ForEach(picker.others) { row($0) }
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 10)
            }
            .scrollIndicators(.never).frame(height: 300).fixedSize(horizontal: false, vertical: true)
            .onChange(of: picker.chosen) { _, id in if let id { scroll.scrollTo(id) } }
        }
    }

    private func heading(_ title: LocalizedStringKey) -> some View {
        Text(title).font(.kwSmall.weight(.semibold)).foregroundStyle(Theme.dim).padding(.horizontal, 10).accessibilityAddTraits(.isHeader)
    }

    /// A click chooses and fills, as Return does.
    private func row(_ item: Item) -> some View {
        let chosen = picker.chosen == item.id
        return Button {
            if !chosen { filler.picker?.choose(item.id) }
            filler.pick()
        } label: {
            HStack(spacing: 8) {
                ItemRow(item: item)
                if chosen { Text(verbatim: "↩").font(.kwSecond).foregroundStyle(Theme.dim).accessibilityHidden(true) }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(chosen ? Theme.text.opacity(0.12) : .clear, in: .rect(cornerRadius: Theme.row, style: .continuous)).hovers(on: !chosen).contentShape(.rect)
        }
        .buttonStyle(Press()).id(item.id).accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private var modes: some View {
        ScrollViewReader { scroll in
            HStack(spacing: 8) {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(picker.modes, id: \.self) { mode in
                            let chosen = picker.mode == mode
                            Button { filler.picker?.choose(mode) } label: {
                                name(mode).font(.kwSecond.weight(.medium)).lineLimit(1).foregroundStyle(chosen ? Theme.mainOn : Theme.text).padding(.horizontal, 12).frame(height: 28)
                                    .background(chosen ? Theme.main : Theme.fill, in: .capsule).contentShape(.capsule)
                            }
                            .buttonStyle(Press()).accessibilityAddTraits(chosen ? .isSelected : []).id(mode)
                        }
                    }
                }
                .scrollIndicators(.never)
                Text(verbatim: "⇥").font(.kwSecond).foregroundStyle(Theme.dim).accessibilityHidden(true)
            }
            .padding(.horizontal, 16).padding(.vertical, 12).accessibilityElement(children: .contain).accessibilityLabel(Text("What to type"))
            .onChange(of: picker.mode) { _, mode in if let mode { scroll.scrollTo(mode) } }
        }
    }

    private func name(_ mode: FillMode) -> Text {
        if case .custom(let name) = mode { Text(verbatim: name) } else { mode.words?.text ?? Text(verbatim: "") }
    }
}
