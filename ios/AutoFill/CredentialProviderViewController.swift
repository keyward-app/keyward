import AuthenticationServices
import CryptoKit
import KeywardKit
import SwiftUI

/// What iOS asked this extension for.
enum Ask {
    case password(sites: [String])
    case code(sites: [String])
    case text
    case passkey(PasskeyAsk, sites: [String])
    case register(ASPasskeyCredentialRequest)
    /// One credential the person already picked above the keyboard.
    case exact(itemID: String, Exact)
    case save(site: String, user: String, password: String, title: String?)
    case setup

    enum Exact { case password, code, passkey(PasskeyAsk) }
}

struct PasskeyAsk {
    let rpID: String
    let clientDataHash: Data
    let allowed: [Data]
    let prf: [Data?: PRFInputs]

    init(_ p: ASPasskeyCredentialRequestParameters) {
        rpID = p.relyingPartyIdentifier
        clientDataHash = p.clientDataHash
        allowed = p.allowedCredentials
        prf = Self.inputs(p.extensionInput?.prf)
    }

    init?(_ request: ASPasskeyCredentialRequest) {
        guard let identity = request.credentialIdentity as? ASPasskeyCredentialIdentity else { return nil }
        rpID = identity.relyingPartyIdentifier
        clientDataHash = request.clientDataHash
        allowed = [identity.credentialID]
        if case .assertion(let input) = request.extensionInput { prf = Self.inputs(input.prf) } else { prf = [:] }
    }

    /// Salts named for one credential go before the common ones.
    private static func inputs(_ prf: ASAuthorizationPublicKeyCredentialPRFAssertionInput?) -> [Data?: PRFInputs] {
        var out: [Data?: PRFInputs] = [:]
        if let common = prf?.inputValues { out[nil] = PRFInputs(first: common.saltInput1, second: common.saltInput2) }
        for (id, v) in prf?.perCredentialInputValues ?? [:] { out[id] = PRFInputs(first: v.saltInput1, second: v.saltInput2) }
        return out
    }

    func salts(for id: Data?) -> PRFInputs? { prf[id] ?? prf[nil] }
}

@MainActor @Observable
final class FillModel {
    var ask: Ask
    private(set) var snapshot: Snapshot?
    private(set) var hasPIN = false
    var error: String?
    var busy = false
    /// The item waiting for the master password it asks for.
    var guarded: (() async throws -> Void)?
    private var passwordTyped = false
    private var vault: Vault?
    private unowned let context: ASCredentialProviderExtensionContext

    init(_ ask: Ask, _ context: ASCredentialProviderExtensionContext) {
        self.ask = ask
        self.context = context
    }

    var signedOut: Bool { vault == nil }
    var biometricOn: Bool { Shared.defaults.bool(forKey: Shared.key("biometric")) }
    var items: [Item] { snapshot?.items.filter { $0.kind == .login && !$0.isTrashed } ?? [] }

    func start() async {
        do {
            let overdue = Shared.toSignOut()
            for slot in overdue { try Shared.signOutByTime(slot) }
            if !overdue.isEmpty { await AutoFillIndex.clear() }
            guard let account = try Shared.storage.account() else { return }
            let vault = try Vault(storage: Shared.storage, account: account)
            self.vault = vault
            hasPIN = await vault.hasPIN
        } catch { self.error = describe(error) }
    }

    func run(_ work: @escaping () async throws -> Void) {
        busy = true
        error = nil
        Task {
            do { try await work() } catch VaultError.keychain(errSecUserCanceled) {} catch { self.error = describe(error) }
            busy = false
        }
    }

    func unlock(password: String) async throws { try await vault?.unlock(password: password); passwordTyped = true; try await opened() }
    func unlock(pin: String) async throws { try await vault?.unlock(pin: pin); try await opened() }
    func unlockBiometric() async throws { try await vault?.unlock(biometric: Shared.biometricContext()); try await opened() }

    private func opened() async throws {
        snapshot = try await vault?.snapshot()
        Shared.noteUse(Shared.slot)
        guard case .exact(let id, let what) = ask else { return }
        guard let item = items.first(where: { $0.id == id }) else { throw VaultError.notFound }
        switch what {
        case .password: try await fill(item)
        case .code: try await fillCode(item)
        case .passkey(let ask):
            guard let passkey = item.passkeys.first(where: { $0.fits(rpID: ask.rpID, allowed: ask.allowed) }) else { throw VaultError.notFound }
            try await sign(passkey, in: item, ask)
        }
    }

    func confirm(password: String) async throws {
        try await vault?.check(password: password)
        passwordTyped = true
        let work = guarded
        guarded = nil
        try await work?()
    }

    private func allowed(_ item: Item, _ work: @escaping () async throws -> Void) async throws {
        if item.needsReprompt, !passwordTyped { guarded = work } else { try await work() }
    }

    func fill(_ item: Item) async throws {
        try await allowed(item) { [context] in
            await context.completeRequest(withSelectedCredential: ASPasswordCredential(user: item.value("username") ?? "", password: item.value("password") ?? ""))
        }
    }

    func fillCode(_ item: Item) async throws {
        guard let totp = item.totp else { throw VaultError.notFound }
        try await allowed(item) { [context] in await context.completeOneTimeCodeRequest(using: ASOneTimeCodeCredential(code: totp.code())) }
    }

    func insert(_ text: String, from item: Item) async throws {
        try await allowed(item) { [context] in await context.completeRequest(withTextToInsert: text) }
    }

    func sign(_ passkey: Passkey, in item: Item, _ ask: PasskeyAsk) async throws {
        try await allowed(item) { [context, vault] in
            let signed = try passkey.assert(rpID: ask.rpID, clientDataHash: ask.clientDataHash, allowed: ask.allowed, verified: true,
                                            prf: ask.salts(for: passkey.rawID))
            if let updated = signed.updated { try await vault?.save(updated, in: item.id) }
            let prf = signed.prf.map {
                ASAuthorizationPublicKeyCredentialPRFAssertionOutput(first: SymmetricKey(data: $0.first), second: $0.second.map { SymmetricKey(data: $0) })
            }
            await context.completeAssertionRequest(using: ASPasskeyAssertionCredential(
                userHandle: signed.userHandle, relyingParty: ask.rpID, signature: signed.signature, clientDataHash: ask.clientDataHash,
                authenticatorData: signed.authenticatorData, credentialID: signed.credentialID,
                extensionOutput: ASPasskeyAssertionCredentialExtensionOutput(prf: prf)))
        }
    }

    /// The passkey is on the server before the site hears of it: the other way
    /// round a failed save would leave a dead way in.
    func register(_ request: ASPasskeyCredentialRequest, into item: Item?) async throws {
        guard let vault, let identity = request.credentialIdentity as? ASPasskeyCredentialIdentity else { return }
        var salts: PRFInputs?, wantsPRF = false
        if case .registration(let input) = request.extensionInput, let prf = input.prf {
            wantsPRF = true
            salts = prf.inputValues.map { PRFInputs(first: $0.saltInput1, second: $0.saltInput2) }
        }
        let excluded = request.excludedCredentials?.map(\.credentialID) ?? []
        if !excluded.isEmpty, items.contains(where: { $0.passkeys.contains { $0.fits(rpID: identity.relyingPartyIdentifier, allowed: excluded) } }) {
            context.cancelRequest(withError: ASExtensionError(.matchedExcludedCredential))
            return
        }
        let made = try Passkey.register(
            rpID: identity.relyingPartyIdentifier, userHandle: identity.userHandle, userName: identity.userName,
            algorithms: request.supportedAlgorithms.map(\.rawValue), verified: true, prf: salts)
        var target = item?.id
        if target == nil {
            var draft = ItemDraft(new: .login)
            draft.name = identity.relyingPartyIdentifier
            draft.values = ["username": identity.userName]
            draft.sites = [SavedSite("https://" + identity.relyingPartyIdentifier)]
            target = try await vault.save(draft)
        }
        try await vault.save(made.passkey, in: target!)
        await reindex(vault)
        let prf = wantsPRF ? made.prf.map {
            ASAuthorizationPublicKeyCredentialPRFRegistrationOutput(first: SymmetricKey(data: $0.first), second: $0.second.map { SymmetricKey(data: $0) })
        } ?? .supported : nil
        await context.completeRegistrationRequest(using: ASPasskeyRegistrationCredential(
            relyingParty: identity.relyingPartyIdentifier, clientDataHash: request.clientDataHash, credentialID: made.credentialID,
            attestationObject: made.attestationObject, extensionOutput: ASPasskeyRegistrationCredentialExtensionOutput(prf: prf)))
    }

    func savePassword(site: String, user: String, password: String, title: String?, into item: Item?) async throws {
        guard let vault else { return }
        var draft = item.map(ItemDraft.init(editing:)) ?? ItemDraft(new: .login)
        if item == nil {
            draft.name = title ?? SiteMatch.host(site) ?? site
            draft.sites = [SavedSite(site.contains("://") ? site : "https://" + site)]
            draft.values["username"] = user
        }
        draft.values["password"] = password
        try await vault.save(draft)
        await reindex(vault)
        if #available(iOS 26.2, *) { await context.completeSavePasswordRequest() }
    }

    private func reindex(_ vault: Vault) async {
        guard let fresh = try? await vault.snapshot() else { return }
        await AutoFillIndex.update(fresh.items)
    }

    func cancel() { context.cancelRequest(withError: ASExtensionError(.userCanceled)) }
    func finishSetup() { context.completeExtensionConfigurationRequest() }
}

final class CredentialProviderViewController: ASCredentialProviderViewController {
    private func show(_ ask: Ask) {
        children.forEach { $0.view.removeFromSuperview(); $0.removeFromParent() }
        let host = UIHostingController(rootView: FillView(model: FillModel(ask, extensionContext)).environment(\.locale, Language.current.locale))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }

    private func needInterface() { extensionContext.cancelRequest(withError: ASExtensionError(.userInteractionRequired)) }

    override func prepareCredentialList(for services: [ASCredentialServiceIdentifier]) { show(.password(sites: services.map(\.identifier))) }

    override func prepareCredentialList(for services: [ASCredentialServiceIdentifier], requestParameters: ASPasskeyCredentialRequestParameters) {
        show(.passkey(PasskeyAsk(requestParameters), sites: services.map(\.identifier)))
    }

    override func prepareOneTimeCodeCredentialList(for services: [ASCredentialServiceIdentifier]) { show(.code(sites: services.map(\.identifier))) }

    override func prepareInterfaceForUserChoosingTextToInsert() { show(.text) }

    /// The vault opens only with the person there, so nothing is given silently.
    override func provideCredentialWithoutUserInteraction(for request: any ASCredentialRequest) { needInterface() }

    override func prepareInterfaceToProvideCredential(for request: any ASCredentialRequest) {
        guard let id = request.credentialIdentity.recordIdentifier else {
            extensionContext.cancelRequest(withError: ASExtensionError(.credentialIdentityNotFound))
            return
        }
        switch request {
        case let passkey as ASPasskeyCredentialRequest:
            guard let ask = PasskeyAsk(passkey) else { return needInterface() }
            show(.exact(itemID: id, .passkey(ask)))
        case is ASOneTimeCodeCredentialRequest: show(.exact(itemID: id, .code))
        default: show(.exact(itemID: id, .password))
        }
    }

    override func prepareInterface(forPasskeyRegistration request: any ASCredentialRequest) {
        if let request = request as? ASPasskeyCredentialRequest { show(.register(request)) }
    }

    override func prepareInterfaceForExtensionConfiguration() { show(.setup) }

    @available(iOS 26.2, *)
    override func performWithoutUserInteractionIfPossible(savePasswordRequest: ASSavePasswordRequest) { needInterface() }

    @available(iOS 26.2, *)
    override func prepareInterface(for request: ASSavePasswordRequest) {
        show(.save(site: request.serviceIdentifier.identifier, user: request.credential.user, password: request.credential.password, title: request.title))
    }

    @available(iOS 26.2, *)
    override func performWithoutUserInteraction(generatePasswordsRequest: ASGeneratePasswordsRequest) {
        extensionContext.completeGeneratePasswordRequest(results: [ASGeneratedPassword(kind: .strong, value: Generator.password())])
    }
}
