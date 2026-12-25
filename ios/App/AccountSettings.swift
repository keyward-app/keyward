import CoreImage
import CoreImage.CIFilterBuiltins
import KeywardKit
import SwiftUI

// MARK: - Root view

struct AccountSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            AccountProfileSection()
            Section {
                NavigationLink { ChangePasswordView() } label: { Label("Change the master password", systemImage: "key") }
                NavigationLink { ChangeKdfView() } label: { Label("Password stretching (KDF)", systemImage: "cpu") }
            }
            if model.account?.server.kind == .bitwarden {
                Section {
                    NavigationLink { TwoFactorView() } label: { Label("Two-step login", systemImage: "lock.shield") }
                    NavigationLink { DevicesView() } label: { Label("Devices", systemImage: "laptopcomputer.and.iphone") }
                }
            }
            Section {
                DeleteAccountRow()
            }
        }
        .listSectionSpacing(.compact)
        .page().spokenTitle("Account").navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Profile section

private struct AccountProfileSection: View {
    @Environment(AppModel.self) private var model
    @State private var profile: AccountProfile?
    @State private var loading = false

    var body: some View {
        Section {
            LabeledContent("Email") { Text(verbatim: profile?.email ?? model.account?.email ?? "") }
            LabeledContent("Server") { Text(verbatim: model.account?.server.base.host() ?? "") }
            if loading {
                LabeledContent("KDF") { ProgressView() }
            } else if let p = profile {
                LabeledContent("KDF") { Text(verbatim: kdfLabel(p.kdf)) }
                if p.twoFactorEnabled {
                    Label("Two-step login is on", systemImage: "checkmark.shield").foregroundStyle(.secondary)
                }
            }
        }
        .task {
            guard let vault = model.vault else { return }
            loading = true
            defer { loading = false }
            do { profile = try await vault.accountProfile() } catch { model.problem = describe(error) }
        }
    }

    private func kdfLabel(_ kdf: Kdf) -> String {
        switch kdf {
        case .pbkdf2(let n): String(spoken: "PBKDF2, \(Int(n)) iterations")
        case .argon2id(let i, let m, let p): String(spoken: "Argon2id, \(Int(i)) iter. · \(Int(m)) MiB · \(Int(p)) threads")
        case .salted(let i, let m, let p, _): String(spoken: "Argon2id, \(Int(i)) iter. · \(Int(m / 1024)) MiB · \(Int(p)) threads")
        }
    }
}

// MARK: - Change password

private struct ChangePasswordView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var current = ""
    @State private var newPW = ""
    @State private var again = ""
    @State private var busy = false
    @State private var failure: Failure?
    @State private var refusal = 0
    @State private var doneAlert = false

    var body: some View {
        List {
            Section {
                SecureField("Current password", text: $current).textContentType(.password)
            }
            Section {
                SecureField("New password", text: $newPW).textContentType(.oneTimeCode)
                SecureField("New password again", text: $again).textContentType(.oneTimeCode)
            } footer: {
                Text("At least 12 characters.")
            }
            if let failure {
                Section { FailureCard(failure: failure).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
            }
            Section {
                PrimaryButton(title: "Change the password", busy: busy) { Task { await submit() } }
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                    .disabled(busy)
            }
        }
        .listSectionSpacing(.compact)
        .page().spokenTitle("Change the master password").navigationBarTitleDisplayMode(.inline)
        .refused(refusal)
        .alert("Password changed", isPresented: $doneAlert) {
            Button("Sign in") { Task { await model.signOut() } }
        } message: {
            Text("The session has ended. Sign in with the new password.")
        }
    }

    private func submit() async {
        guard newPW == again else {
            failure = Failure(title: String(spoken: "The passwords do not match"), text: "")
            refusal += 1; return
        }
        guard newPW.count >= 12 else {
            failure = Failure(title: String(spoken: "The master password takes at least 12 characters"), text: "")
            refusal += 1; return
        }
        guard newPW != current else {
            failure = Failure(title: String(spoken: "The new password is the current one"), text: "")
            refusal += 1; return
        }
        guard let vault = model.vault else { return }
        busy = true
        failure = nil
        do {
            let outcome = try await vault.changePassword(current: current, new: newPW)
            current = ""; newPW = ""; again = ""
            switch outcome {
            case .needsRelogin:
                doneAlert = true
            case .stayedSignedIn:
                dismiss()
                model.problem = String(spoken: "The password was changed.")
                // Clear biometric/PIN from model since vault cleared them
                model.keyChanged()
            }
        } catch {
            failure = Failure(error)
            refusal += 1
        }
        busy = false
    }
}

// MARK: - Change KDF

private struct ChangeKdfView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var algorithm = KdfAlgorithm.argon2id
    @State private var pbkdfIterations: Double = 600_000
    @State private var argonIterations: Double = 3
    @State private var argonMemory: Double = 64
    @State private var argonParallelism: Double = 4
    @State private var busy = false
    @State private var failure: Failure?
    @State private var refusal = 0
    @State private var doneAlert = false

    private enum KdfAlgorithm: String, CaseIterable, Identifiable {
        case pbkdf2 = "PBKDF2"
        case argon2id = "Argon2id"
        var id: String { rawValue }
    }

    private var isBitwarden: Bool { model.account?.server.kind == .bitwarden }

    var body: some View {
        List {
            if isBitwarden {
                Section {
                    Picker("Algorithm", selection: $algorithm) {
                        ForEach(KdfAlgorithm.allCases) { a in Text(verbatim: a.rawValue).tag(a) }
                    }
                }
            }
            if !isBitwarden || algorithm == .pbkdf2 {
                if isBitwarden {
                    Section {
                        LabeledContent("Iterations") {
                            Text(verbatim: Int(pbkdfIterations).formatted())
                        }
                        Slider(value: $pbkdfIterations, in: 100_000...2_000_000, step: 100_000)
                    } footer: {
                        Text(verbatim: "\(100_000.formatted()) … \(2_000_000.formatted())")
                    }
                }
            }
            if !isBitwarden || algorithm == .argon2id {
                Section {
                    LabeledContent("Iterations") { Text(verbatim: Int(argonIterations).formatted()) }
                    Slider(value: $argonIterations, in: 2...10, step: 1)
                    LabeledContent("Memory, MiB") { Text(verbatim: Int(argonMemory).formatted()) }
                    Slider(value: $argonMemory, in: 16...1024, step: 16)
                    LabeledContent("Threads") { Text(verbatim: Int(argonParallelism).formatted()) }
                    Slider(value: $argonParallelism, in: 1...16, step: 1)
                } footer: {
                    Text("Iterations 2…10, memory 16…1024 MiB, threads 1…16")
                }
            }
            Section {
                SecureField("Master password", text: $password).textContentType(.password)
            }
            if let failure {
                Section { FailureCard(failure: failure).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
            }
            Section {
                PrimaryButton(title: "Change the KDF", busy: busy) { Task { await submit() } }
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                    .disabled(busy)
            }
        }
        .listSectionSpacing(.compact)
        .page().spokenTitle("Password stretching (KDF)").navigationBarTitleDisplayMode(.inline)
        .refused(refusal)
        .onAppear { adoptCurrentKdf() }
        .alert("KDF changed", isPresented: $doneAlert) {
            Button("Sign in") { Task { await model.signOut() } }
        } message: {
            Text("The session has ended. Sign in with the new settings.")
        }
    }

    private func adoptCurrentKdf() {
        switch model.account?.kdf {
        case .pbkdf2(let n): algorithm = .pbkdf2; pbkdfIterations = Double(n)
        case .argon2id(let i, let m, let p): algorithm = .argon2id; argonIterations = Double(i); argonMemory = Double(m); argonParallelism = Double(p)
        case .salted(let i, let m, let p, _): algorithm = .argon2id; argonIterations = Double(i); argonMemory = Double(m / 1024); argonParallelism = Double(p)
        case nil: break
        }
    }

    private func buildKdf() -> Kdf {
        if isBitwarden {
            switch algorithm {
            case .pbkdf2: return .pbkdf2(iterations: UInt32(pbkdfIterations))
            case .argon2id: return .argon2id(iterations: UInt32(argonIterations), memoryMiB: UInt32(argonMemory), parallelism: UInt32(argonParallelism))
            }
        } else {
            if case .salted(_, _, _, let salt) = model.account?.kdf {
                return .salted(iterations: UInt32(argonIterations), memoryKiB: UInt32(argonMemory) * 1024, parallelism: UInt32(argonParallelism), salt: salt)
            }
            return .salted(iterations: UInt32(argonIterations), memoryKiB: UInt32(argonMemory) * 1024, parallelism: UInt32(argonParallelism), salt: Data())
        }
    }

    private func submit() async {
        guard let vault = model.vault else { return }
        busy = true
        failure = nil
        do {
            let outcome = try await vault.changeKdf(password: password, kdf: buildKdf())
            password = ""
            switch outcome {
            case .needsRelogin: doneAlert = true
            case .stayedSignedIn:
                dismiss()
                model.problem = String(spoken: "The KDF was changed.")
                model.keyChanged()
            }
        } catch {
            failure = Failure(error)
            refusal += 1
        }
        busy = false
    }
}

// MARK: - Two-step login

private struct TwoFactorView: View {
    @Environment(AppModel.self) private var model
    @State private var methods: [TwoFactorMethod] = []
    @State private var loading = false
    @State private var failure: Failure?
    @State private var settingUp: TwoFactorSetupSheet?
    @State private var disablingProvider: Int?
    @State private var disablePassword = ""
    @State private var showDisableAlert = false
    @State private var showRecovery = false

    private enum TwoFactorSetupSheet: Identifiable {
        case authenticator, email
        var id: Int { switch self { case .authenticator: 0; case .email: 1 } }
    }

    var body: some View {
        List {
            if loading {
                Section { HStack { Spacer(); ProgressView(); Spacer() } }
            }
            if let failure {
                Section { FailureCard(failure: failure).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
            }
            Section {
                TwoFactorRow(name: String(spoken: "Authenticator app"), provider: 0, methods: methods) {
                    settingUp = .authenticator
                } onDisable: { p in disablingProvider = p; showDisableAlert = true }
                TwoFactorRow(name: String(spoken: "Email"), provider: 1, methods: methods) {
                    settingUp = .email
                } onDisable: { p in disablingProvider = p; showDisableAlert = true }
            }
            let others = methods.filter { $0.id != 0 && $0.id != 1 }
            if !others.isEmpty {
                Section("Other") {
                    ForEach(others) { m in
                        TwoFactorRow(name: m.name, provider: m.id, methods: methods, onSetup: nil) { p in
                            disablingProvider = p; showDisableAlert = true
                        }
                    }
                }
            }
            Section {
                Button { showRecovery = true } label: { Label("Recovery code", systemImage: "key.horizontal") }
            }
        }
        .listSectionSpacing(.compact)
        .page().spokenTitle("Two-step login").navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .sheet(item: $settingUp) { sheet in
            NavigationStack {
                switch sheet {
                case .authenticator: AuthenticatorSetupView(onDone: { Task { await load() } })
                case .email: EmailTwoFactorView(onDone: { Task { await load() } })
                }
            }
        }
        .sheet(isPresented: $showRecovery) { NavigationStack { RecoveryCodeView() } }
        .alert("Turn off two-step login?", isPresented: $showDisableAlert) {
            SecureField("Master password", text: $disablePassword)
            Button("Turn off", role: .destructive) {
                let p = disablingProvider; let pw = disablePassword
                disablePassword = ""
                guard let p else { return }
                Task { await disable(provider: p, password: pw) }
            }
            Button("Cancel", role: .cancel) { disablePassword = "" }
        } message: {
            Text("Your account will be less protected.")
        }
    }

    private func load() async {
        guard let vault = model.vault else { return }
        loading = true
        do { methods = try await vault.allTwoFactorMethods() }
        catch { failure = Failure(error) }
        loading = false
    }

    private func disable(provider: Int, password: String) async {
        guard let vault = model.vault else { return }
        do {
            try await vault.twoFactorDisable(password: password, provider: provider)
            await load()
        } catch { failure = Failure(error) }
    }
}

private struct TwoFactorRow: View {
    let name: String
    let provider: Int
    let methods: [TwoFactorMethod]
    let onSetup: (() -> Void)?
    let onDisable: (Int) -> Void

    private var isEnabled: Bool { methods.first(where: { $0.id == provider })?.enabled ?? false }

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name)
                Text(isEnabled ? "On" : "Off").font(.footnote).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if isEnabled {
                Button { onDisable(provider) } label: {
                    Text("Turn off").foregroundStyle(.red).font(.subheadline)
                }
                .buttonStyle(.plain)
            } else if let onSetup {
                Button { onSetup() } label: {
                    Text("Set up").font(.subheadline)
                }
                .buttonStyle(.plain)
            }
        }
        .contentShape(.rect)
    }
}

// MARK: - Authenticator setup

private struct AuthenticatorSetupView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let onDone: () -> Void
    @State private var setup: AuthenticatorSetup?
    @State private var password = ""
    @State private var code = ""
    @State private var busy = false
    @State private var failure: Failure?
    @State private var refusal = 0
    @State private var phase = Phase.password

    private enum Phase { case password, setup }

    var body: some View {
        List {
            switch phase {
            case .password:
                Section {
                    SecureField("Master password", text: $password).textContentType(.password)
                } footer: {
                    Text("The password is checked before the secret is shown.")
                }
                if let failure {
                    Section { FailureCard(failure: failure).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
                }
                Section {
                    PrimaryButton(title: "Continue", busy: busy) { Task { await fetchSetup() } }
                        .listRowInsets(EdgeInsets()).listRowBackground(Color.clear).disabled(busy)
                }
            case .setup:
                if let s = setup {
                    Section {
                        if let img = qrImage(s.otpauth) {
                            HStack {
                                Spacer()
                                Unseen { Image(uiImage: img).interpolation(.none).resizable().frame(width: 180, height: 180) }
                                    .frame(width: 180, height: 180).accessibilityElement().accessibilityAddTraits(.isImage)
                                    .accessibilityLabel("QR code")
                                Spacer()
                            }
                        }
                        HStack {
                            Unseen(s.key, touchable: true).font(.body.monospaced()).textSelection(.enabled)
                            Spacer(minLength: 0)
                            Button { Shared.copy(s.key) } label: {
                                Image(systemName: "doc.on.doc").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    } header: {
                        Text("Scan the QR code or copy the secret into your authenticator app.")
                    }
                    Section {
                        TextField("6-digit code", text: $code).keyboardType(.numberPad).textContentType(.oneTimeCode)
                    }
                    if let failure {
                        Section { FailureCard(failure: failure).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
                    }
                    Section {
                        PrimaryButton(title: "Turn on", busy: busy) { Task { await enable(s) } }
                            .listRowInsets(EdgeInsets()).listRowBackground(Color.clear).disabled(busy)
                    }
                }
            }
        }
        .listSectionSpacing(.compact)
        .page().spokenTitle("Authenticator app").navigationBarTitleDisplayMode(.inline)
        .refused(refusal)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        }
    }

    private func fetchSetup() async {
        guard let vault = model.vault else { return }
        busy = true; failure = nil
        do {
            setup = try await vault.authenticatorSetup(password: password)
            phase = .setup
        } catch {
            failure = Failure(error); refusal += 1
        }
        busy = false
    }

    private func enable(_ setup: AuthenticatorSetup) async {
        guard let vault = model.vault else { return }
        busy = true; failure = nil
        do {
            try await vault.authenticatorEnable(password: password, setup: setup, code: code)
            dismiss(); onDone()
        } catch {
            failure = Failure(error); refusal += 1
        }
        busy = false
    }

    private func qrImage(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        return CIContext().createCGImage(scaled, from: scaled.extent).map { UIImage(cgImage: $0) }
    }
}

// MARK: - Email two-factor

private struct EmailTwoFactorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let onDone: () -> Void
    @State private var sent: EmailTwoFactorSetup?
    @State private var password = ""
    @State private var email = ""
    @State private var code = ""
    @State private var busy = false
    @State private var failure: Failure?
    @State private var refusal = 0

    var body: some View {
        List {
            Section {
                SecureField("Master password", text: $password).textContentType(.password)
                TextField("Email for codes", text: $email).textContentType(.emailAddress).keyboardType(.emailAddress)
            }
            if sent != nil {
                Section {
                    TextField("Code from the email", text: $code).keyboardType(.numberPad).textContentType(.oneTimeCode)
                } footer: {
                    Text("Check your email for the code.")
                }
            }
            if let failure {
                Section { FailureCard(failure: failure).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
            }
            Section {
                if sent == nil {
                    PrimaryButton(title: "Send code", busy: busy) { Task { await sendCode() } }
                        .listRowInsets(EdgeInsets()).listRowBackground(Color.clear).disabled(busy)
                } else {
                    PrimaryButton(title: "Turn on", busy: busy) { Task { await enable() } }
                        .listRowInsets(EdgeInsets()).listRowBackground(Color.clear).disabled(busy)
                }
            }
        }
        .listSectionSpacing(.compact)
        .page().spokenTitle("Email").navigationBarTitleDisplayMode(.inline)
        .refused(refusal)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        }
        .onAppear { email = model.account?.email ?? "" }
    }

    private func sendCode() async {
        guard let vault = model.vault else { return }
        busy = true; failure = nil
        do {
            sent = try await vault.emailTwoFactorSend(password: password, email: email)
        } catch {
            failure = Failure(error); refusal += 1
        }
        busy = false
    }

    private func enable() async {
        guard let vault = model.vault, let sent else { return }
        busy = true; failure = nil
        do {
            try await vault.emailTwoFactorEnable(password: password, setup: sent, code: code)
            dismiss(); onDone()
        } catch {
            failure = Failure(error); refusal += 1
        }
        busy = false
    }
}

// MARK: - Recovery code

private struct RecoveryCodeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var code: String?
    @State private var busy = false
    @State private var failure: Failure?
    @State private var refusal = 0

    var body: some View {
        List {
            if let code {
                Section {
                    HStack {
                        Unseen(code, touchable: true).font(.body.monospaced()).textSelection(.enabled)
                        Spacer(minLength: 0)
                        Button { Shared.copy(code) } label: {
                            Image(systemName: "doc.on.doc").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                } footer: {
                    Text("Save this code somewhere safe. It is the only way to get in if you lose all your two-step devices.")
                }
            } else {
                Section {
                    SecureField("Master password", text: $password).textContentType(.password)
                }
                if let failure {
                    Section { FailureCard(failure: failure).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
                }
                Section {
                    PrimaryButton(title: "Show recovery code", busy: busy) { Task { await fetch() } }
                        .listRowInsets(EdgeInsets()).listRowBackground(Color.clear).disabled(busy)
                }
            }
        }
        .listSectionSpacing(.compact)
        .page().spokenTitle("Recovery code").navigationBarTitleDisplayMode(.inline)
        .refused(refusal)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
        }
    }

    private func fetch() async {
        guard let vault = model.vault else { return }
        busy = true; failure = nil
        do {
            code = try await vault.recoveryCode(password: password)
        } catch {
            failure = Failure(error); refusal += 1
        }
        busy = false
    }
}

// MARK: - Devices

private struct DevicesView: View {
    @Environment(AppModel.self) private var model
    @State private var devices: [DeviceInfo] = []
    @State private var loading = false
    @State private var failure: Failure?
    @State private var showSignOutAll = false
    @State private var signOutPassword = ""

    var body: some View {
        List {
            if loading {
                Section { HStack { Spacer(); ProgressView(); Spacer() } }
            }
            if let failure {
                Section { FailureCard(failure: failure).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
            }
            if !devices.isEmpty {
                Section {
                    ForEach(devices) { device in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(verbatim: device.name ?? family(device)).font(.body)
                                if device.isCurrent {
                                    Text("This device").font(.caption).foregroundStyle(.secondary)
                                        .padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(.secondary.opacity(0.15), in: .capsule)
                                }
                            }
                            Text(verbatim: family(device)).font(.footnote).foregroundStyle(.secondary)
                            if let date = device.creationDate {
                                Text(verbatim: formattedDate(date)).font(.footnote).foregroundStyle(.tertiary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            Section {
                Button(role: .destructive) { showSignOutAll = true } label: {
                    Label("Sign out everywhere", systemImage: "arrow.right.square").foregroundStyle(.red)
                }
                .accessibilityLabel("Sign out everywhere")
            }
        }
        .listSectionSpacing(.compact)
        .page().spokenTitle("Devices").navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .alert("Sign out of all devices?", isPresented: $showSignOutAll) {
            SecureField("Master password", text: $signOutPassword)
            Button("Sign out everywhere", role: .destructive) {
                let pw = signOutPassword; signOutPassword = ""
                Task { await signOutAll(password: pw) }
            }
            Button("Cancel", role: .cancel) { signOutPassword = "" }
        } message: {
            Text("Every session ends, including this one.")
        }
    }

    private func load() async {
        guard let vault = model.vault else { return }
        loading = true
        do { devices = try await vault.listDevices().sorted { $0.isCurrent && !$1.isCurrent } }
        catch { failure = Failure(error) }
        loading = false
    }

    private func signOutAll(password: String) async {
        guard let vault = model.vault else { return }
        do {
            try await vault.signOutEverywhere(password: password)
            await model.signOut()
        } catch { failure = Failure(error) }
    }

    private func family(_ device: DeviceInfo) -> String {
        switch device.family {
        case .phone: String(spoken: "Phone")
        case .browser: String(spoken: "Browser")
        case .desktop: String(spoken: "Computer")
        case .commandLine: String(spoken: "Command line")
        case .other: String(spoken: "Other device")
        }
    }

    private func formattedDate(_ iso: String) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: iso) ?? ISO8601DateFormatter().date(from: iso) {
            return date.formatted(date: .abbreviated, time: .omitted)
        }
        return iso
    }
}

// MARK: - Delete account

private struct DeleteAccountRow: View {
    @Environment(AppModel.self) private var model
    @State private var showing = false
    @State private var password = ""
    @State private var confirmation = ""
    @State private var busy = false
    @State private var failure: Failure?
    @State private var refusal = 0

    private let required = "DELETE"

    var body: some View {
        Button(role: .destructive) { showing = true } label: {
            Label("Delete the account", systemImage: "trash").foregroundStyle(.red)
        }
        .sheet(isPresented: $showing) {
            NavigationStack {
                List {
                    Section {
                        Text("The account and all its personal items are deleted from the server for good. This cannot be undone.")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    .listRowBackground(Color.clear)
                    Section {
                        SecureField("Master password", text: $password).textContentType(.password)
                    }
                    Section {
                        TextField("Type DELETE to confirm", text: $confirmation)
                            .autocorrectionDisabled().textInputAutocapitalization(.characters)
                    } footer: {
                        Text("Type DELETE in capital letters.")
                    }
                    if let failure {
                        Section { FailureCard(failure: failure).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
                    }
                    Section {
                        PrimaryButton(title: "Delete for good", busy: busy) { Task { await submit() } }
                            .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                            .disabled(busy || confirmation != required)
                    }
                }
                .listSectionSpacing(.compact)
                .page().spokenTitle("Delete the account").navigationBarTitleDisplayMode(.inline)
                .refused(refusal)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { showing = false } }
                }
            }
        }
    }

    private func submit() async {
        guard confirmation == required, let vault = model.vault else { return }
        busy = true; failure = nil
        do {
            try await vault.deleteAccount(password: password)
            await model.signOut()
        } catch {
            failure = Failure(error); refusal += 1
        }
        busy = false
    }
}
