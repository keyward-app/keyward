import KeywardKit
import SwiftUI

// MARK: - The words

struct WordInputView: View {
    @Binding var words: [String]
    @FocusState private var focused: Int?

    var body: some View {
        WordGrid { i in
            TextField("", text: Binding { words[i] } set: { type($0, at: i) })
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .keyboardType(.asciiCapable).textContentType(.none)
                .focused($focused, equals: i)
                .submitLabel(i < words.count - 1 ? .next : .done)
                .onSubmit { focused = next(i) }
                .accessibilityLabel(Text("Word \(i + 1)"))
        } highlighted: { focused == $0 }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) { suggestions }
        }
    }

    /// The keyboard's own suggestions are off: it would learn the words.
    @ViewBuilder private var suggestions: some View {
        let typed = focused.map { words[$0] } ?? ""
        ScrollView(.horizontal) {
            HStack {
                ForEach(typed.isEmpty ? [] : RecoveryPhrase.wordList.filter { $0.hasPrefix(typed) }.prefix(8), id: \.self) { word in
                    Button { if let i = focused { words[i] = word; focused = next(i) } } label: { Text(verbatim: word) }
                        .buttonStyle(.bordered).buttonBorderShape(.capsule)
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    private func next(_ i: Int) -> Int? { i < words.count - 1 ? i + 1 : nil }

    /// A space goes to the next word; several words at once fill the fields that follow.
    private func type(_ text: String, at i: Int) {
        let parts = text.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard text.contains(where: \.isWhitespace), !parts.isEmpty else { words[i] = parts.first ?? ""; return }
        for (j, word) in parts.prefix(words.count - i).enumerated() { words[i + j] = word }
        focused = next(min(i + parts.count, words.count) - 1)
    }
}

private struct WordGrid<Cell: View>: View {
    @ViewBuilder let cell: (Int) -> Cell
    var highlighted: (Int) -> Bool = { _ in false }

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
            ForEach(0..<RecoveryPhrase.wordCount, id: \.self) { i in
                HStack(spacing: 4) {
                    Text(verbatim: "\(i + 1)").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 22, alignment: .trailing)
                    cell(i).font(.body.monospaced()).frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 8).frame(minHeight: 44)
                .background(highlighted(i) ? Theme.accent.opacity(0.15) : Theme.cell, in: .rect(cornerRadius: 8))
            }
        }
        .privacySensitive()
    }
}

private struct RecoveryPage<Content: View>: View {
    let title: LocalizedStringKey
    let detail: LocalizedStringKey
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.kwTitle)
                    Text(detail).foregroundStyle(.secondary)
                }
                content
            }
            .padding(20).frame(maxWidth: 480).frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .page().navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Create

struct RecoveryCreateView: View {
    /// The phrase that waits to be checked and gives way to the new one.
    var replacing: String?
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    private enum Step { case create, show, check }
    @State private var step = Step.create
    @State private var password = ""
    @State private var code = ""
    @State private var needsCode = false
    /// Made once: after a lost answer the same words are sent again.
    @State private var phrase: RecoveryPhrase?
    @State private var busy = false
    @State private var failure: Failure?
    @State private var refusals = 0

    var body: some View {
        NavigationStack {
            Group {
                switch step {
                case .create: create
                case .show: if let phrase { show(phrase) }
                case .check: RecoveryCheckPage(again: { step = .show }, done: { dismiss() })
                }
            }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .interactiveDismissDisabled(step != .create)
    }

    private var create: some View {
        RecoveryPage(title: "Create your recovery phrase", detail: replacing == nil && model.recovery?.id == nil
            ? "If you forget your master password, these 24 words are the only way back to your vault. Nobody can reset it for you."
            : "You will get 24 new words. A phrase you have checked before keeps working until you have checked the new one.") {
            Field(title: "Master password", text: $password, secret: true)
            if needsCode { Field(title: "Code", text: $code, mono: true, content: .oneTimeCode) }
            FailureCard(failure: failure)
            PrimaryButton(title: "Show my 24 words", busy: busy) { Task { await make() } }
                .disabled(password.isEmpty || needsCode && code.isEmpty)
        }
        .refused(refusals)
    }

    private func show(_ phrase: RecoveryPhrase) -> some View {
        RecoveryPage(title: "Write down these 24 words",
                     detail: "On paper, in this order. Anyone who has them can open your vault, so do not photograph them or save them in a file.") {
            let words = phrase.words
            WordGrid { Text(verbatim: words[$0]) }
            VStack(alignment: .leading, spacing: 4) {
                Text("Also write on the paper:").foregroundStyle(.secondary)
                Text(verbatim: "\(model.account?.email ?? "") · \(phrase.mark)").font(.body.monospaced())
            }
            PrimaryButton(title: "I have written them down") { step = .check }
        }
    }

    private func make() async {
        guard let vault = model.vault else { return }
        busy = true; failure = nil
        defer { busy = false }
        do {
            let phrase = try self.phrase ?? .random()
            self.phrase = phrase
            _ = try await vault.createRecoveryKey(phrase: phrase, password: password, secondFactorCode: needsCode ? code : nil, replacePending: replacing)
            password = ""; code = ""
            step = .show
        } catch APIError.badTwoFactor where !needsCode {
            needsCode = true
        } catch {
            code = ""
            failure = recoveryFailure(error); refusals += 1
        }
    }
}

// MARK: - Check

struct RecoveryCheckView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            RecoveryCheckPage(done: { dismiss() })
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

private struct RecoveryCheckPage: View {
    var again: (() -> Void)?
    let done: () -> Void
    @Environment(AppModel.self) private var model
    @State private var words = Array(repeating: "", count: RecoveryPhrase.wordCount)
    @State private var busy = false
    @State private var failure: Failure?
    @State private var refusals = 0

    var body: some View {
        RecoveryPage(title: "Type the phrase from your paper", detail: "This proves that what you wrote down really opens your vault.") {
            WordInputView(words: $words)
            FailureCard(failure: failure)
            PrimaryButton(title: "Check the phrase", busy: busy) { Task { await check() } }.disabled(words.contains(""))
            if let again { Button("Show the words again", action: again).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 44) }
        }
        .refused(refusals)
    }

    private func check() async {
        guard let vault = model.vault else { return }
        busy = true; failure = nil
        defer { busy = false }
        do {
            try await vault.confirmRecoveryKey(phrase: RecoveryPhrase(words.joined(separator: " ")))
            done()
        } catch { failure = recoveryFailure(error); refusals += 1 }
    }
}

// MARK: - Forgot the password

struct RecoveryForgotView: View {
    let server: Server
    let slot: String
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var words = Array(repeating: "", count: RecoveryPhrase.wordCount)
    /// The phrase and the account it opens, once the server has found it.
    @State private var found: (phrase: RecoveryPhrase, email: String)?
    @State private var password = ""
    @State private var repeated = ""
    @State private var busy = false
    @State private var failure: Failure?
    @State private var refusals = 0
    /// The new password is set, but signing in with it failed.
    @State private var saved = false

    var body: some View {
        NavigationStack {
            Group {
                if let found { choose(found.phrase, found.email) } else { enter }
            }
            .refused(refusals)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: close).disabled(busy) } }
        }
        .interactiveDismissDisabled(busy || saved)
        .onAppear { model.typesPhrase = true }
        .onDisappear { model.typesPhrase = false }
    }

    private var enter: some View {
        RecoveryPage(title: "Recover your vault", detail: "Type the 24 words of your recovery phrase. You do not need your old password.") {
            WordInputView(words: $words)
            FailureCard(failure: failure)
            PrimaryButton(title: "Continue", busy: busy) {
                run {
                    let phrase = try RecoveryPhrase(words.joined(separator: " "))
                    found = (phrase, try await Vault.account(of: phrase, storage: Shared.storage(slot), server: server))
                }
            }
            .disabled(words.contains(""))
        }
    }

    private func choose(_ phrase: RecoveryPhrase, _ email: String) -> some View {
        RecoveryPage(title: "Choose a new master password",
                     detail: "The phrase is right. This is the account \(email). All other devices will be signed out, and the second factor will be turned off. Only this phrase will keep working: any other one stops.") {
            Field(title: "New master password", text: $password, secret: true)
            Field(title: "Repeat the new master password", text: $repeated, secret: true)
            FailureCard(failure: failure)
            PrimaryButton(title: "Save and open my vault", busy: busy) {
                guard password.count >= 12 else { return refuse(String(spoken: "The master password takes at least 12 characters")) }
                guard password == repeated else { return refuse(String(spoken: "The passwords do not match")) }
                run {
                    let vault = try await Vault.recover(storage: Shared.storage(slot), server: server, phrase: phrase, newPassword: password)
                    await model.signedIn(vault, slot: slot)
                    dismiss()
                }
            }
            .disabled(password.isEmpty || repeated.isEmpty)
        }
    }

    /// The copy on the phone opens with the old password only: left locked, it would refuse the new one.
    private func close() {
        guard saved, slot == model.slot, model.phase == .locked else { return dismiss() }
        Task { await model.signOut(); dismiss() }
    }

    private func refuse(_ title: String) {
        failure = Failure(title: title, text: ""); refusals += 1
    }

    private func run(_ work: @escaping () async throws -> Void) {
        busy = true; failure = nil
        Task {
            defer { busy = false }
            do { try await work() } catch {
                if case RecoveryFlowError.savedNotSignedIn = error { saved = true }
                failure = recoveryFailure(error); refusals += 1
            }
        }
    }
}

// MARK: - The step after unlocking, and the row in settings

private enum RecoverySheet: Identifiable {
    case create(replacing: String?), check

    var id: Bool { if case .check = self { true } else { false } }
}

private extension View {
    func recovery(_ sheet: Binding<RecoverySheet?>, model: AppModel) -> some View {
        self.sheet(item: sheet, onDismiss: { Task { await model.sync() } }) {
            switch $0 {
            case .create(let pending): RecoveryCreateView(replacing: pending)
            case .check: RecoveryCheckView()
            }
        }
    }
}

struct RecoveryGateView: View {
    @Environment(AppModel.self) private var model
    @State private var sheet: RecoverySheet?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Spacer()
            BrandMark(size: 48).accessibilityHidden(true)
            if let state = model.recovery, state.status == .pending {
                Text("Your recovery phrase is not checked yet").font(.kwTitle)
                Text(state.id == nil
                     ? "Type it once from your paper, so that you know it opens your vault."
                     : "Type the new one once from your paper. Until then the phrase you checked before works too, so keep both papers.")
                    .foregroundStyle(.secondary)
                PrimaryButton(title: "I have it on paper") { sheet = .check }
                Button("I do not have it, make a new one") { sheet = .create(replacing: state.pendingId) }.frame(maxWidth: .infinity, minHeight: 44)
            } else {
                Text("Create your recovery phrase").font(.kwTitle)
                Text("If you forget your master password, these 24 words are the only way back to your vault. Nobody can reset it for you.")
                    .foregroundStyle(.secondary)
                PrimaryButton(title: "Create a phrase") { sheet = .create(replacing: nil) }
            }
            Spacer()
            Button("Open the vault for now") { model.showsRecoveryGate = false }.foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 44)
        }
        .padding(.horizontal, 20).frame(maxWidth: 480).frame(maxWidth: .infinity, maxHeight: .infinity)
        .page()
        .recovery($sheet, model: model)
    }
}

struct RecoverySettingsSection: View {
    @Environment(AppModel.self) private var model
    @State private var sheet: RecoverySheet?

    var body: some View {
        if let state = model.recovery {
            Section {
                switch state.status {
                case .missing:
                    LabeledContent("Not created") { Button("Create") { sheet = .create(replacing: nil) } }
                case .pending:
                    LabeledContent("Not checked yet") { Button("Check") { sheet = .check } }
                    Button("Make a new one") { sheet = .create(replacing: state.pendingId) }
                case .active:
                    LabeledContent("Checked") { if let date = state.confirmed { Text(date, format: .dateTime.day().month().year()) } }
                    Button("Replace") { sheet = .create(replacing: nil) }
                }
            } header: {
                // On the section it would be given to every row, and two sheets of one state open none.
                Text("Recovery phrase").recovery($sheet, model: model)
            }
        }
    }
}

// MARK: - Refusals

private func recoveryFailure(_ error: any Error) -> Failure {
    let title: String, text: String
    switch error {
    case RecoveryError.wordCount(let n):
        (title, text) = (String(spoken: "A phrase has 24 words; \(n) are filled in."), "")
    case RecoveryError.unknownWords(let positions):
        let numbers = positions.map(String.init).formatted(.list(type: .and))
        (title, text) = (String(spoken: "Not in the word list: \(numbers)"), String(spoken: "Check the spelling of the words with these numbers."))
    case RecoveryError.checksum:
        (title, text) = (String(spoken: "These words are not a phrase together"), String(spoken: "Each of them is in the list, but one is wrong, or two are swapped."))
    case RecoveryError.keysDiffer, is CryptoError, RecoveryFlowError.envelopeInvalid:
        (title, text) = (String(spoken: "The server's copy of the key does not open"), String(spoken: "The phrase itself is right. Do not throw the paper away."))
    case RecoveryFlowError.phraseUnknown:
        (title, text) = (String(spoken: "No account has this phrase."), String(spoken: "It may have been replaced: look for a newer paper."))
    case RecoveryFlowError.phraseGone:
        (title, text) = (String(spoken: "This phrase was replaced on another device."), String(spoken: "It no longer works. Create a new one."))
    case RecoveryFlowError.phraseMismatch:
        (title, text) = (String(spoken: "This is a valid phrase, but not the new one."), String(spoken: "Check that you took the right paper."))
    case RecoveryFlowError.pendingExists:
        (title, text) = (String(spoken: "Another device has just made its own phrase"), String(spoken: "These words were not saved. Close this screen and start again."))
    case RecoveryFlowError.expired:
        (title, text) = (String(spoken: "This took too long. Try again."), "")
    case RecoveryFlowError.otherAccount(let email):
        (title, text) = (String(spoken: "This phrase is of another account"), String(spoken: "It opens \(email). Nothing was changed."))
    case RecoveryFlowError.maybeSaved(let why):
        (title, text) = (String(spoken: "The connection was lost: it is not known whether the new password was saved"), String(spoken: "Try again with the same phrase. \(describe(why))"))
    case RecoveryFlowError.savedNotSignedIn(let why):
        (title, text) = (String(spoken: "The new password is set, but signing in failed"), String(spoken: "Close this screen and sign in with the new password. \(describe(why))"))
    default:
        (title, text) = (String(spoken: "It did not work"), describe(error))
    }
    return Failure(title: title, text: text)
}
