import AuthenticationServices
#if os(macOS)
import KeywardDesk
#endif
import KeywardKit
import LocalAuthentication
import SwiftUI

enum Shared {
    static let group = "group.app.keyward.ios"

    /// Full build shares a vault with the AutoFill extension through the app group.
    /// A free personal team cannot sign an app group, so when the container is
    /// absent we fall back to this app's own sandbox — the vault still works,
    /// only AutoFill (which needs the shared container) does not.
    static let hasGroup = Platform.container != nil

    static var base: URL {
        Platform.container ?? Platform.home
    }

    /// Every account has a slot: its own directory, keychain service and settings.
    /// The first one is unnamed, as it was when there was only one.
    static func storage(_ slot: String) -> VaultStorage {
        VaultStorage(directory: base.appending(path: slot.isEmpty ? "vault" : "vault-\(slot)"),
                     keychain: Platform.keychain(slot), rules: rules(slot))
    }

    /// The Mac alone asks before every show and copy. The false vault is not written about outside its own copy.
    private static func rules(_ slot: String) -> RuleBook? {
        #if os(macOS)
        guard slot != Wipe.decoy else { return nil }
        // Something else in its place is not "nothing there".
        let list = RuleBook.Place { defaults.object(forKey: ruleBook).map { $0 as? Data ?? Data() } } set: { defaults.set($0, forKey: ruleBook) }
        return RuleBook(list: list, witness: .init { try Platform.keychain("guard").get("rules") } set: { try Platform.keychain("guard").set($0, for: "rules") })
        #else
        return nil
        #endif
    }

    private static let ruleBook = "ruleBook"

    /// The account in use, in the app and in AutoFill.
    static var storage: VaultStorage { storage(slot) }

    static var slot: String {
        get { defaults.string(forKey: "slot") ?? "" }
        set { defaults.set(newValue, forKey: "slot") }
    }

    static var slots: [String] {
        get { defaults.stringArray(forKey: "slots") ?? [""] }
        set { defaults.set(newValue, forKey: "slots") }
    }

    /// A setting that belongs to one account.
    static func key(_ name: String, _ slot: String = Shared.slot) -> String { slot.isEmpty ? name : "\(name).\(slot)" }

    static func forget(_ slot: String) throws {
        try storage(slot).forget()
        for name in ["biometric", "biometricOffered", "opened", "space", "lockSeconds", "syncedAt", "organizations", "signsOut", "usedAt", "secretRule"] { defaults.removeObject(forKey: key(name, slot)) }
    }

    /// Below zero: only when the app closes. Unnamed is the choice made before accounts had their own.
    static func lockSeconds(_ slot: String) -> Double {
        (defaults.object(forKey: key("lockSeconds", slot)) ?? defaults.object(forKey: "lockSeconds")) as? Double ?? 60
    }

    /// When the time is out, the account leaves this phone instead of being locked.
    static func signsOut(_ slot: String) -> Bool { defaults.bool(forKey: key("signsOut", slot)) }

    /// Kept on disk: the time away also counts while the app is closed.
    static func noteUse(_ slot: String, at time: Date = .now) { defaults.set(time, forKey: key("usedAt", slot)) }

    /// `launch`: the app was closed before this moment.
    static func toSignOut(launch: Bool = false) -> [String] {
        slots.filter { slot in
            guard signsOut(slot) else { return false }
            let limit = lockSeconds(slot)
            guard limit >= 0 else { return launch }
            guard let used = defaults.object(forKey: key("usedAt", slot)) as? Date else { return false }
            // A clock turned back must not buy time.
            return !(-60..<limit).contains(Date.now.timeIntervalSince(used))
        }
    }

    /// An account that left by time. Its address and its choice of time wait for the next sign-in.
    struct Returning: Codable {
        let id: String
        let email: String
        let server: Server
        let lockSeconds: Double
    }

    static var returning: [Returning] {
        get { defaults.data(forKey: "returning").flatMap { try? JSONDecoder().decode([Returning].self, from: $0) } ?? [] }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: "returning") }
    }

    static func signOutByTime(_ slot: String) throws {
        let account = try storage(slot).account()
        let seconds = lockSeconds(slot)
        if let account { keepPlainRule(of: account, slot) }
        try forget(slot)
        slots.removeAll { $0 == slot }
        if self.slot == slot { self.slot = slots.first ?? "" }
        guard let account else { return }
        returning = returning.filter { $0.id != account.id || $0.server != account.server }
            + [Returning(id: account.id, email: account.email, server: account.server, lockSeconds: seconds)]
    }

    /// Before the slot is forgotten: a setting of a trial version whose vault was not opened since. The rule of any other is in the book already.
    static func keepPlainRule(of account: Account, _ slot: String) {
        #if os(macOS)
        PlainRules(defaults).keep(key("secretRule", slot), of: account)
        #endif
    }

    static func welcomeBack(_ account: Account, _ slot: String) {
        guard let known = returning.first(where: { $0.id == account.id && $0.server == account.server }) else { return }
        defaults.set(known.lockSeconds, forKey: key("lockSeconds", slot))
        defaults.set(true, forKey: key("signsOut", slot))
        returning.removeAll { $0.id == account.id && $0.server == account.server }
    }

    /// Without the app group a suite named after it silently drops every write.
    static var defaults: UserDefaults { Platform.domain == Bundle.main.bundleIdentifier ? .standard : UserDefaults(suiteName: Platform.domain)! }
    /// `signedOut`: the last account left by itself. A wipe leaves nothing at all.
    static func eraseDefaults(signedOut: Bool = false) {
        let language = Language.current, kept = signedOut ? ["keptRules", ruleBook].map { ($0, defaults.object(forKey: $0)) } : []
        defaults.removePersistentDomain(forName: Platform.domain)
        for (name, value) in kept where value != nil { defaults.set(value, forKey: name) }
        language.use()
    }

    struct Biometry {
        let name: String
        let icon: String
        /// False when nothing is enrolled or the user refused this app.
        let ready: Bool
    }

    static func biometry() -> Biometry? {
        let context = LAContext()
        let ready = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        return switch context.biometryType {
        case .faceID: Biometry(name: "Face ID", icon: "faceid", ready: ready)
        case .touchID: Biometry(name: "Touch ID", icon: "touchid", ready: ready)
        default: nil
        }
    }

    static func confirmBiometry() async throws {
        let context = LAContext()
        context.localizedFallbackTitle = ""
        _ = try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: String(spoken: "Unlock your vault"))
    }

    static func biometricContext() -> LAContext {
        let context = LAContext()
        context.localizedReason = String(spoken: "Unlock your vault")
        context.localizedFallbackTitle = ""
        return context
    }

    /// Stays on this device unless the user shares it, and wipes itself.
    @MainActor static func copy(_ text: String) {
        let seconds = defaults.object(forKey: "clipboardSeconds") as? Double ?? 30
        Platform.copy(text, for: seconds, shared: defaults.bool(forKey: "clipboardShared"))
    }
}

#if os(macOS)
extension Text {
    /// Said wherever Touch ID goes without the chip (`BiometricLock`).
    static var withoutChip: Text {
        Text("Touch ID without the security chip: keyward asks for the finger itself and keeps the key in the keychain. Whoever knows the login password of this Mac can take the key out without a finger, from a backup too, and open your vault.")
    }
}
#endif

extension Failure {
    init(_ error: any Error) {
        switch error {
        case APIError.unreachable(let why):
            self.init(title: String(spoken: "The server does not answer"), text: why, icon: "wifi.exclamationmark")
        case APIError.rateLimited:
            self.init(title: String(spoken: "Too many tries"), text: String(spoken: "The server asks to wait a minute."), icon: "hourglass")
        case APIError.badTwoFactor, APIError.badNewDeviceCode:
            self.init(title: String(spoken: "The code did not work"), text: String(spoken: "Type the newest code: an old one no longer works."))
        case APIError.badServerURL:
            self.init(title: String(spoken: "This is not a server address"), text: String(spoken: "It looks like https://vault.example.com."))
        case VaultError.wrongPIN(let left):
            self.init(title: String(spoken: "Wrong PIN"), text: String(spoken: "Tries left: \(left). Then only the master password opens the vault."))
        case VaultError.pinWiped:
            self.init(title: String(spoken: "The PIN is erased"), text: String(spoken: "Unlock with your master password."))
        case CryptoError.kdfOutOfRange:
            self.init(title: String(spoken: "Unsafe server settings"), text: String(spoken: "The server has no such account, or its key settings are too weak. The password was not sent."), icon: "exclamationmark.shield.fill")
        default: self.init(title: String(spoken: "It did not work"), text: describe(error))
        }
    }
}

func describe(_ error: any Error) -> String {
    switch error {
    case APIError.badServerURL: String(spoken: "Enter an https:// server address.")
    case APIError.unreachable(let why): String(spoken: "The server is unreachable: \(why)")
    case APIError.badPassword: String(spoken: "Wrong email or master password.")
    case APIError.badTwoFactor, APIError.badNewDeviceCode: String(spoken: "The code did not work. Try a fresh one.")
    case APIError.rateLimited: String(spoken: "Too many tries. Wait a minute.")
    case APIError.sessionEnded, APIError.unauthorized: String(spoken: "The server ended this session. Sign out and sign in again.")
    case APIError.conflict: String(spoken: "The same value was changed on another device. Close the form to see it.")
    case APIError.refused(let message): message
    case APIError.status(let code): String(spoken: "The server answered \(code).")
    case CryptoError.kdfOutOfRange: String(spoken: "The server asked for unsafe key settings, so the password was not sent.")
    case VaultError.wrongPIN(let left): String(spoken: "Wrong PIN. Tries left: \(left)")
    case VaultError.pinWiped: String(spoken: "The PIN is erased. Use your master password.")
    case VaultError.keychain(errSecAuthFailed): String(spoken: "You were not recognised. Use your password or PIN.")
    case VaultError.chipRefused: String(spoken: "The security chip did not make a key. Try once more. Your master password still opens the vault.")
    case VaultError.nameEmpty: String(spoken: "Give the item a name.")
    case VaultFile.Problem.needsPassword: String(spoken: "The file is locked. Type its password.")
    case VaultFile.Problem.wrongPassword: String(spoken: "This password does not open the file.")
    case VaultFile.Problem.lockedToAccount: String(spoken: "This file opens only inside the account it came from. Export it again with a password.")
    case VaultFile.Problem.unknown: String(spoken: "This is not an export of a password manager: a JSON file of Bitwarden or a CSV table is needed.")
    case VaultError.onlyOwner: String(spoken: "You are the only owner of an organization. Hand it over to someone else first, then delete the account.")
    case VaultError.noKeyForItem: String(spoken: "There is no key for this organisation.")
    case SharingError.notAnInvitation: String(spoken: "This is not a link of an invitation.")
    case SharingError.otherServer(let host): String(spoken: "This invitation is from \(host), another server than this account's.")
    case SharingError.spent: String(spoken: "The invitation was used, cancelled or is out of date. Ask for a new one.")
    case SharingError.forged: String(spoken: "The invitation was changed on its way. Do not join: ask for a new one in another chat.")
    case SharingError.alreadyIn: String(spoken: "You are already in this organization.")
    case SharingError.changedKeys(let email): String(spoken: "The server gives other keys for \(email) than before. Nothing is shared with them: someone may pretend to be them.")
    case SharingError.damagedItems: String(spoken: "Some items do not open, so the keys cannot be changed.")
    case SSHKey.Problem.empty: String(spoken: "Paste a private key or choose its file.")
    case SSHKey.Problem.isPublic: String(spoken: "This is a public key. The private one is needed: it begins with BEGIN … PRIVATE KEY.")
    case SSHKey.Problem.hasPassphrase: String(spoken: "This key is under a passphrase, and keyward cannot open such keys yet. Take the passphrase off a copy of the file with ssh-keygen -p, import the copy and delete it.")
    case SSHKey.Problem.damaged: String(spoken: "The key is damaged or not whole. Copy all of it, with the first and the last line.")
    case SSHKey.Problem.unsupported: String(spoken: "This is not a private key that keyward reads: OpenSSH or RSA in PEM is needed.")
    case PasskeyError.wrongSite: String(spoken: "This passkey belongs to another site.")
    default: error.localizedDescription
    }
}

/// Tells iOS what can be filled, so suggestions show above the keyboard. Only
/// names and sites go there, never a secret.
enum AutoFillIndex {
    static func update(_ items: [Item]) async {
        let store = ASCredentialIdentityStore.shared
        guard await store.state().isEnabled else { return }
        var out: [any ASCredentialIdentity] = []
        for item in items where item.kind == .login && !item.isTrashed {
            for uri in item.sites.filter(\.isForSystem).map(\.text) {
                let site = ASCredentialServiceIdentifier(identifier: uri, type: uri.contains("://") ? .URL : .domain)
                if item.canViewPassword, !item.subtitle.isEmpty {
                    out.append(ASPasswordCredentialIdentity(serviceIdentifier: site, user: item.subtitle, recordIdentifier: item.id))
                }
                if item.hasTOTP {
                    out.append(ASOneTimeCodeCredentialIdentity(serviceIdentifier: site, label: item.subtitle.isEmpty ? item.name : item.subtitle,
                                                               recordIdentifier: item.id))
                }
            }
            for passkey in item.passkeys {
                guard let id = passkey.rawID else { continue }
                out.append(ASPasskeyCredentialIdentity(relyingPartyIdentifier: passkey.rpID, userName: passkey.userName ?? item.subtitle,
                                                       credentialID: id, userHandle: passkey.userHandle ?? Data(), recordIdentifier: item.id))
            }
        }
        try? await store.replaceCredentialIdentities(out)
    }

    static func clear() async { try? await ASCredentialIdentityStore.shared.removeAllCredentialIdentities() }
}
