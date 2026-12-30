import AuthenticationServices
import KeywardKit
import SwiftUI

struct SignInView: View {
    enum Region: Hashable { case cloud, own }
    enum Step: Equatable { case password, twoFactor([Int]), newDevice }

    /// Where the account goes: an added one has a place of its own.
    var slot = Shared.slot
    @Environment(AppModel.self) private var model
    @State private var region = Region.cloud
    /// The Bitwarden cloud, .com or .eu, that accepted the password.
    @State private var home: Server?
    @State private var address = ""
    @State private var email = ""
    @State private var password = ""
    /// The password once its field is emptied; see `emptied`.
    @State private var held = ""
    @State private var step = Step.password
    @State private var provider = 0
    /// Each page works once; the next try asks the server for new ones.
    @State private var pages: TwoFactorPages?
    @Environment(\.webAuthenticationSession) private var web
    @State private var code = ""
    @State private var remember = true
    @State private var busy = false
    @State private var failure: Failure?
    @State private var refusals = 0
    @State private var mismatch = false
    /// A cloud named key settings too weak to send the password with.
    @State private var weak = false
    @State private var returning = false
    @State private var forgotPassword = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                BrandMark(size: 88).padding(.top, 40).padding(.bottom, 8)
                switch step {
                case .password: credentials
                case .twoFactor(let providers): twoFactor(providers)
                case .newDevice:
                    heading("Confirm this device", "We sent a code to \(email).")
                    CodeField(text: $code, wrong: failure != nil, filled: submitCode).refused(refusals)
                }
                FailureCard(failure: failure)
                PrimaryButton(title: step == .password ? "Sign in" : "Continue", busy: busy, action: submit)
                    .disabled(email.isEmpty || (step == .password ? password.isEmpty : !onPage && code.count < (sixDigits ? CodeField.length : 1)))
                if step != .password {
                    Button("Back") { step = .password; password = held; code = ""; failure = nil }.frame(maxWidth: .infinity, minHeight: 44)
                }
            }
            .padding(.horizontal, 20).frame(maxWidth: 480).frame(maxWidth: .infinity)
        }
        .onChange(of: [email, password, address]) { if !busy { failure = nil; mismatch = false } }
        .onChange(of: code) { if !busy, !code.isEmpty { failure = nil } }
        .onChange(of: region) { failure = nil; mismatch = false }
        .onChange(of: provider) { code = ""; failure = nil }
        .onAppear {
            guard email.isEmpty, let known = Shared.returning.last else { return }
            returning = true
            email = known.email
            if known.server != .us, known.server != .eu { region = .own; address = known.server.base.absoluteString }
        }
        .page()
        .scrollDismissesKeyboard(.interactively)
    }

    private func heading(_ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        VStack(spacing: 6) {
            Text(title).font(.kwTitle)
            Text(detail).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity).padding(.bottom, 8)
    }

    @ViewBuilder private var credentials: some View {
        heading("Sign in", returning ? "The time you set is out, so the vault was erased from this phone." : "Bitwarden, Vaultwarden or your own server.")
        Segments("Server", selection: $region) {
            Text(verbatim: "Bitwarden").tag(Region.cloud)
            Text("Own server").tag(Region.own)
        }
        if region == .own { Field(title: "Server address", text: $address, mono: true, keyboard: .URL, content: .URL) }
        Group {
            Field(title: "Email", text: $email, keyboard: .emailAddress, content: .emailAddress, wrong: mismatch)
            Field(title: "Master password", text: $password, secret: true, wrong: mismatch)
        }
        .refused(refusals)
        if region == .own, let server = try? Server(selfHosted: address) {
            Button("I have a recovery phrase") { forgotPassword = true }
                .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 44)
                .sheet(isPresented: $forgotPassword) { RecoveryForgotView(server: server, slot: slot) }
        }
    }

    @ViewBuilder private func twoFactor(_ providers: [Int]) -> some View {
        let supported = Self.methods.filter(providers.contains)
        if supported.isEmpty {
            heading("Two-step login", "This account only allows security methods that are not supported here yet.")
        } else {
            heading("Two-step login", Self.hint(provider))
            if supported.count > 1 {
                let names = ForEach(supported, id: \.self) { Text(Self.name($0)).tag($0) }
                if supported.count > 3 { Picker("Method", selection: $provider) { names }.pickerStyle(.menu).tint(Theme.accent) } else { Segments("Method", selection: $provider) { names } }
            }
            if onPage {}
            else if sixDigits { CodeField(text: $code, wrong: failure != nil, filled: submitCode).refused(refusals) }
            else { Field(title: "Code", text: $code, mono: true, keyboard: provider == 3 ? .default : .numberPad, content: .oneTimeCode, wrong: failure != nil).refused(refusals) }
            if provider == 1 { Button("Send the email") { run { try await sendEmail() } }.frame(minHeight: 44) }
            Toggle("Remember this device", isOn: $remember)
        }
    }

    /// The easiest first.
    private static let methods = [TwoFactorPages.organizationDuo, TwoFactorPages.securityKey, 0, 3, TwoFactorPages.duo, 1]

    private static func name(_ method: Int) -> LocalizedStringKey {
        switch method {
        case 1: "Email"
        case 3: "YubiKey"
        case TwoFactorPages.securityKey: "Security key"
        case TwoFactorPages.duo: "Duo"
        case TwoFactorPages.organizationDuo: "Duo at work"
        default: "App"
        }
    }

    private static func hint(_ method: Int) -> LocalizedStringKey {
        switch method {
        case 1: "Enter the code from the email."
        case 3: "Touch your YubiKey in the field."
        case TwoFactorPages.securityKey: "Your server opens its page: confirm there with the key or passkey."
        case TwoFactorPages.duo, TwoFactorPages.organizationDuo: "Duo opens its page: confirm the sign-in there."
        default: "Enter the code from your authenticator app."
        }
    }

    /// Confirmed on a web page, so there is no code to type.
    private var onPage: Bool {
        guard case .twoFactor = step else { return false }
        return [TwoFactorPages.duo, TwoFactorPages.organizationDuo, TwoFactorPages.securityKey].contains(provider)
    }

    private func confirmOnPage() async throws -> String {
        let url = try pages?.page(for: provider, title: String(spoken: "Two-step login"), button: String(spoken: "Use the security key"), back: String(spoken: "Back to keyward"))
        pages = nil
        guard let url else { throw APIError.refused(String(spoken: "The server did not offer this method. Choose another one.")) }
        let answer = try await web.authenticate(using: url, callback: .customScheme(TwoFactorPages.scheme), preferredBrowserSession: .ephemeral, additionalHeaderFields: [:])
        return try TwoFactorPages.token(from: answer, provider: provider)
    }

    /// A YubiKey types a long code, and an own server may send longer ones by email.
    private var sixDigits: Bool { step == .newDevice || provider == 0 || (provider == 1 && region == .cloud) }

    private func submitCode() { if !busy { submit() } }

    private func server() throws -> Server { region == .own ? try Server(selfHosted: address) : home ?? .us }

    /// Only the password tells which cloud has the account: for an unknown email a
    /// cloud invents key settings and a salt, sometimes weak ones.
    private func signIn(second: SecondFactor?, newDeviceCode: String?) async throws -> Vault.SignIn {
        func ask(_ server: Server) async throws -> Vault.SignIn {
            try await Vault.signIn(storage: Shared.storage(slot), server: server, email: email, password: held,
                                   second: second, newDeviceCode: newDeviceCode)
        }
        if step == .password { home = nil }
        if region == .own || home != nil { return try await ask(server()) }
        weak = false
        for cloud in [Server.us, .eu] {
            do {
                let answer = try await ask(cloud)
                home = cloud
                return answer
            } catch APIError.badPassword {
            } catch CryptoError.kdfOutOfRange { weak = true }
        }
        throw APIError.badPassword
    }

    private var wrongPassword: Failure {
        if region == .own {
            Failure(title: String(spoken: "Wrong email or password"),
                    text: String(spoken: "The server did not accept this pair. Open the eye and check the keyboard language and capital letters."))
        } else {
            Failure(title: String(spoken: "No such account and password"),
                    text: weak
                        ? String(spoken: "Neither bitwarden.com nor bitwarden.eu accepted them. If the account is old, raise its KDF iterations to 600000 in the web vault first.")
                        : String(spoken: "Neither bitwarden.com nor bitwarden.eu accepted them. For Vaultwarden or keyward choose “Own server”."))
        }
    }

    private func sendEmail() async throws {
        try await Vault.sendTwoFactorEmail(storage: Shared.storage(slot), server: server(), email: email, password: held)
    }

    private func submit() {
        run {
            if step == .password { held = password }
            let code = code.trimmingCharacters(in: .whitespaces)
            if onPage, pages == nil {
                let answer = try await signIn(second: nil, newDeviceCode: nil)
                guard case .twoFactor(_, let fresh) = answer else { return await go(on: answer) }
                pages = fresh
            }
            var second: SecondFactor?
            if case .twoFactor = step { second = .code(provider: provider, token: onPage ? try await confirmOnPage() : code, remember: remember) }
            await go(on: try await signIn(second: second, newDeviceCode: step == .newDevice ? code : nil))
        }
    }

    private func go(on answer: Vault.SignIn) async {
        await emptied($password)
        switch answer {
        case .done(let vault):
            held = ""
            await model.signedIn(vault, slot: slot)
        case .twoFactor(let providers, let fresh):
            pages = fresh
            provider = Self.methods.first(where: providers.contains) ?? 0
            step = .twoFactor(providers)
        case .newDevice:
            step = .newDevice
        }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        busy = true
        failure = nil
        mismatch = false
        // The keyboard would cover the answer.
        Platform.hideKeyboard()
        Task {
            do { try await work() } catch ASWebAuthenticationSessionError.canceledLogin {} catch {
                withAnimation(.easeOut(duration: 0.2)) {
                    mismatch = error as? APIError == .badPassword
                    failure = mismatch ? wrongPassword : Failure(error)
                }
                refusals += 1
                // A code works once, and a new one would be typed in front of it.
                if [.badTwoFactor, .badNewDeviceCode].contains(error as? APIError) { code = "" }
            }
            busy = false
        }
    }
}

/// A secure field that leaves the screen filled makes iOS offer to keep the
/// master password in Apple's Passwords, so it is emptied and redrawn first.
@MainActor private func emptied(_ field: Binding<String>) async {
    field.wrappedValue = ""
    try? await Task.sleep(for: .milliseconds(100))
}

struct LockView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scene
    @State private var secret = ""
    @State private var usePassword = false
    @State private var busy = false
    @State private var failure: Failure?
    @State private var refusals = 0
    @State private var leaving = false
    @State private var typing = false
    @State private var forgotPassword = false
    @AppStorage("wipeOnLock", store: Shared.defaults) private var wipes = true
    @AppStorage("trap", store: Shared.defaults) private var trap = false
    @AppStorage("trapLink", store: Shared.defaults) private var link = false
    private let biometry = Shared.biometry()

    private var pin: Bool { model.hasPIN && !usePassword }

    var body: some View {
        VStack(spacing: 16) {
            Spacer(minLength: 16)
            BrandScene(name: .locked, width: 224).padding(.bottom, 12)
            Text("Vault is locked").font(.kwTitle).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            if model.profiles.count > 1 {
                Menu {
                    ForEach(model.profiles.filter { $0.slot != model.slot }) { other in
                        Button { Task { await model.use(other) } } label: {
                            Text(verbatim: other.account.email)
                            Text(verbatim: other.account.server.base.host() ?? "")
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(verbatim: model.account?.email ?? "").lineLimit(1).truncationMode(.middle)
                        Image(decorative: "chevron.up.chevron.down").font(.kwSmall)
                    }
                    .frame(minHeight: 44)
                }
                .foregroundStyle(.secondary).accessibilityHint(Text("Switches the account"))
            } else {
                Text(verbatim: model.account?.email ?? "").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Group { if let biometry, model.biometricOn, !typing { face(biometry) } else { typed } }.padding(.top, 8)
            Spacer(minLength: 16)
            if trap, link { Button("Forgot the password?") { Task { await model.wipe() } }.frame(maxWidth: .infinity, minHeight: 44) }
            if model.account?.server.kind == .keyward {
                Button("I have a recovery phrase") { forgotPassword = true }
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 44)
            }
            if trap, wipes { WipeButton() }
            Button("Sign out") { leaving = true }.foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 44)
        }
        .padding(.horizontal, 20).frame(maxWidth: 480).fitted().page()
        .onChange(of: scene, initial: true) { _, now in
            if now == .active, model.takeAskOnOpen() { biometric() }
        }
        .confirmationDialog("Sign out and erase the vault from this phone?", isPresented: $leaving, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { Task { await model.signOut() } }
        }
        .sheet(isPresented: $forgotPassword) {
            if let account = model.account {
                RecoveryForgotView(server: account.server, slot: model.slot)
            }
        }
    }

    @ViewBuilder private func face(_ biometry: Shared.Biometry) -> some View {
        FailureCard(failure: failure)
        PrimaryButton(title: "Unlock with \(biometry.name)", icon: biometry.icon, busy: busy, action: biometric)
        Button(model.hasPIN ? "Use PIN or password" : "Use password") { typing = true; failure = nil }
            .foregroundStyle(.primary).frame(maxWidth: .infinity, minHeight: 44)
    }

    @ViewBuilder private var typed: some View {
        Field(title: pin ? "PIN" : "Master password", text: $secret, secret: true, keyboard: pin ? .numberPad : .default, wrong: failure != nil)
            .id(pin).refused(refusals)
            .onChange(of: secret) { if !secret.isEmpty { failure = nil } }
        FailureCard(failure: failure)
        PrimaryButton(title: "Unlock", busy: busy) {
            let typed = secret, pin = pin
            run {
                await emptied($secret)
                if pin { try await model.unlock(pin: typed) } else { try await model.unlock(password: typed) }
            }
        }
        .disabled(secret.isEmpty)
        HStack {
            if let biometry, model.biometricOn {
                Button { typing = false; biometric() } label: { Label(biometry.name, image: biometry.icon) }
            }
            Spacer()
            if model.hasPIN { Button(usePassword ? "Use PIN" : "Use password") { usePassword.toggle(); secret = "" } }
        }
        .foregroundStyle(Theme.accent).frame(minHeight: 44)
    }

    private func biometric() { run { try await model.unlockBiometric() } }

    private func run(_ work: @escaping () async throws -> Void) {
        busy = true
        failure = nil
        Task {
            do { try await work() } catch VaultError.keychain(errSecUserCanceled) {} catch {
                withAnimation(.easeOut(duration: 0.2)) {
                    failure = error as? APIError == .badPassword
                        ? Failure(title: String(spoken: "Wrong master password"), text: String(spoken: "Open the eye and check the keyboard language and capital letters."))
                        : Failure(error)
                }
                refusals += 1
            }
            secret = ""
            busy = false
        }
    }
}

/// Asked once after the vault opens; Settings has the same switch.
struct BiometricOffer: View {
    let biometry: Shared.Biometry
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            Image(decorative: biometry.icon).font(.system(size: 48)).foregroundStyle(Theme.secret).frame(width: 104, height: 104).background(Theme.main, in: .circle).padding(.bottom, 4).accessibilityHidden(true)
            Text("Unlock with \(biometry.name)?").font(.kwLead.weight(.bold))
            Text("No need to type the master password every time.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            #if os(macOS)
            if !Keychain.hasChip { Text.withoutChip.font(.kwSmall).fixedSize(horizontal: false, vertical: true) }
            #endif
            Spacer(minLength: 0)
            PrimaryButton(title: "Turn on \(biometry.name)", icon: biometry.icon) {
                Task { await model.setBiometric(true); dismiss() }
            }
            Button("Not now") { dismiss() }.frame(maxWidth: .infinity, minHeight: 44)
        }
        .multilineTextAlignment(.center).padding(.horizontal, 24).padding(.top, 36).padding(.bottom, 12)
        .presentationDetents([.height(400)])
    }
}
