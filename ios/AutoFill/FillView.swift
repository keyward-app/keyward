import AuthenticationServices
import KeywardKit
import SwiftUI

struct FillView: View {
    @State var model: FillModel
    @State private var secret = ""
    @State private var usePassword = false
    @State private var query = ""
    @State private var ready = false
    @State private var foreign: Item?

    var body: some View {
        NavigationStack {
            Group {
                if case .setup = model.ask { setup }
                else if !ready { Color.clear }
                else if model.signedOut { ContentUnavailableView("Sign in first", systemImage: "lock", description: Text("Open keyward and sign in to your vault.")) }
                else if model.snapshot == nil { unlock }
                else if model.guarded != nil { confirm }
                else { list }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(.systemGroupedBackground))
            .spokenTitle("keyward").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.cancel() } } }
        }
        .task {
            await model.start()
            ready = true
            if case .setup = model.ask { return }
            if model.biometricOn, !model.signedOut { model.run { try await model.unlockBiometric() } }
        }
    }

    private var setup: some View {
        VStack(spacing: 16) {
            Spacer()
            Monogram(name: "k", icon: "checkmark", size: 72)
            Text("AutoFill is on").font(.kwTitle)
            Text("Passwords, passkeys and codes from keyward now show above the keyboard.").foregroundStyle(.secondary).multilineTextAlignment(.center)
            Spacer()
            PrimaryButton(title: "Done") { model.finishSetup() }
        }
        .padding(20)
    }

    private var unlock: some View {
        let pin = model.hasPIN && !usePassword
        return VStack(alignment: .leading, spacing: 16) {
            Text("Unlock keyward").font(.kwTitle)
            Field(title: pin ? "PIN" : "Master password", text: $secret, secret: true, keyboard: pin ? .numberPad : .default).id(pin)
            ErrorLine(text: model.error)
            PrimaryButton(title: "Unlock", busy: model.busy) {
                let typed = secret
                secret = ""
                model.run { if pin { try await model.unlock(pin: typed) } else { try await model.unlock(password: typed) } }
            }
            .disabled(secret.isEmpty)
            HStack {
                if model.biometricOn { Button { model.run { try await model.unlockBiometric() } } label: { Label("Face ID", systemImage: "faceid") } }
                Spacer()
                if model.hasPIN { Button(usePassword ? "Use PIN" : "Use password") { usePassword.toggle(); secret = "" } }
            }
            .foregroundStyle(Theme.accent).frame(minHeight: 44)
            Spacer()
        }
        .padding(20)
    }

    private var confirm: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("This item asks for the password again.").font(.kwHeading)
            Field(title: "Master password", text: $secret, secret: true)
            ErrorLine(text: model.error)
            PrimaryButton(title: "Continue", busy: model.busy) {
                let typed = secret
                secret = ""
                model.run { try await model.confirm(password: typed) }
            }
            .disabled(secret.isEmpty)
            Spacer()
        }
        .padding(20)
    }

    private var list: some View {
        List {
            if let error = model.error { Section { ErrorLine(text: error) } }
            if model.busy { Section { ProgressView().frame(maxWidth: .infinity) } }
            switch model.ask {
            case .password(let sites):
                rows(model.items.filter(\.canViewPassword), sites) { item in { try await model.fill(item) } }
            case .code(let sites):
                rows(model.items.filter(\.hasTOTP), sites) { item in { try await model.fillCode(item) } }
            case .passkey(let ask, let sites):
                passkeys(ask)
                rows(model.items.filter(\.canViewPassword), sites) { item in { try await model.fill(item) } }
            case .text: text
            case .register(let request): register(request)
            case .save(let site, let user, let password, let title): save(site, user, password, title)
            case .exact, .setup: EmptyView()
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $query, prompt: "Name, login or site")
        .disabled(model.busy)
    }

    private func row(_ item: Item, _ work: @escaping () async throws -> Void) -> some View {
        Button { model.run(work) } label: { ItemLine(name: item.name, detail: item.subtitle) }.buttonStyle(.plain)
    }

    @ViewBuilder private func rows(_ items: [Item], _ sites: [String], _ work: @escaping (Item) -> () async throws -> Void) -> some View {
        let found = items.filter { query.isEmpty || $0.matches(query) }
        let here = found.filter { $0.belongs(to: sites) }
        let others = found.filter { !$0.belongs(to: sites) }
        if !here.isEmpty { Section("For this site") { ForEach(here) { row($0, work($0)) } } }
        if !others.isEmpty { Section("Other logins") { ForEach(others) { item in
            // An app without a site of its own names none: there is nothing to compare with.
            Button { if sites.isEmpty { model.run(work(item)) } else { foreign = item } } label: { ItemLine(name: item.name, detail: item.subtitle) }
                .buttonStyle(.plain)
                .confirmationDialog("This login is saved for another site.", isPresented: Binding { foreign?.id == item.id } set: { if !$0 { foreign = nil } }, titleVisibility: .visible) {
                    Button("Fill anyway") { model.run(work(item)) }
                } message: {
                    Text("Now open: \(sites.joined(separator: ", ")). Saved for: \(item.uris.isEmpty ? "-" : item.uris.joined(separator: ", ")). A fake site looks just like the real one.")
                }
        } } }
        if found.isEmpty { ContentUnavailableView("Nothing here", systemImage: "tray") }
    }

    @ViewBuilder private func passkeys(_ ask: PasskeyAsk) -> some View {
        let found = model.items.flatMap { item in item.passkeys.filter { $0.fits(rpID: ask.rpID, allowed: ask.allowed) }.map { (item, $0) } }
        if !found.isEmpty {
            Section("Passkeys") {
                ForEach(found, id: \.1.credentialID) { item, passkey in
                    Button { model.run { try await model.sign(passkey, in: item, ask) } } label: {
                        ItemLine(name: item.name, detail: passkey.userName ?? item.subtitle, icon: "person.badge.key")
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder private var text: some View {
        let all = model.snapshot?.items.filter { !$0.isTrashed && (query.isEmpty || $0.matches(query)) } ?? []
        Section {
            ForEach(all) { item in
                Menu {
                    ForEach(item.kind.fieldNames.filter { $0 != "totp" && ($0 != "password" || item.canViewPassword) && item.value($0)?.isEmpty == false }, id: \.self) { name in
                        Button(fieldTitle(name)) { model.run { try await model.insert(item.value(name) ?? "", from: item) } }
                    }
                    if let totp = item.totp { Button("One-time code") { model.run { try await model.insert(totp.code(), from: item) } } }
                    ForEach(Array(item.fields.filter { $0.kind != .linked && !$0.value.isEmpty }.enumerated()), id: \.offset) { _, field in
                        Button(field.name) { model.run { try await model.insert(field.value, from: item) } }
                    }
                } label: { ItemLine(name: item.name, detail: item.subtitle) }
            }
        }
    }

    @ViewBuilder private func register(_ request: ASPasskeyCredentialRequest) -> some View {
        if let identity = request.credentialIdentity as? ASPasskeyCredentialIdentity {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Save a passkey").font(.kwTitle)
                    Text(verbatim: "\(identity.relyingPartyIdentifier) · \(identity.userName)").foregroundStyle(.secondary)
                }
                PrimaryButton(title: "Save as a new login", icon: "plus", busy: model.busy) { model.run { try await model.register(request, into: nil) } }
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            }
            let homes = model.items.filter { $0.canEdit && $0.belongs(to: [identity.relyingPartyIdentifier]) }
            if !homes.isEmpty {
                Section("Add to a login") { ForEach(homes) { item in row(item) { try await model.register(request, into: item) } } }
            }
        }
    }

    @ViewBuilder private func save(_ site: String, _ user: String, _ password: String, _ title: String?) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text("Save the password").font(.kwTitle)
                Text(verbatim: "\(SiteMatch.host(site) ?? site) · \(user)").foregroundStyle(.secondary)
            }
            PrimaryButton(title: "Save as a new login", icon: "plus", busy: model.busy) {
                model.run { try await model.savePassword(site: site, user: user, password: password, title: title, into: nil) }
            }
            .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
        }
        let same = model.items.filter { $0.canEdit && $0.belongs(to: [site]) }
        if !same.isEmpty {
            Section("Update a login") {
                ForEach(same) { item in row(item) { try await model.savePassword(site: site, user: user, password: password, title: title, into: item) } }
            }
        }
    }
}

struct ItemLine: View {
    let name: String
    let detail: String
    var icon: String?

    var body: some View {
        HStack(spacing: 12) {
            Monogram(name: name, icon: icon)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name).lineLimit(1)
                if !detail.isEmpty { Text(verbatim: detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer()
        }
    }
}
