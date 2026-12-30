import CryptoKit
import Foundation
import LocalAuthentication

public struct Account: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let email: String
    public let server: Server
    public let kdf: Kdf
    /// What the master password opens, as the server gave it: Bitwarden's user key,
    /// or the private keys of a keyward-server account.
    let protectedKey: String
    let privateKey: String?
}

public struct Snapshot: Sendable {
    public struct Named: Identifiable, Hashable, Sendable {
        public let id: String
        public let name: String
        public let organizationID: String?
        public let readOnly: Bool
        /// The collection a folder belongs to, on servers where folders do.
        public var collectionID: String? = nil
        /// Of an organization: whether this account may delete it.
        public var isOwned = false
        /// Of an organization: whether this account lets people in and out.
        public var isManaged = false
        /// Of an organization: whether this account may add collections to it.
        public var makesCollections = false
        /// Of a collection: what this account may do with it.
        public var isRenamable = false
        public var isDeletable = false
    }

    public private(set) var items: [Item]
    public let folders: [Named]
    public let collections: [Named]
    public let organizations: [Named]
    /// Items that did not open: said, never silently dropped.
    public let unreadable: Int

    /// What this vault says of confirming every show and copy; read by the Mac alone. `nil`: never set. Empty: it cannot be trusted.
    public internal(set) var secretRule: Data?

    private let foldersAreShared: Bool

    init(items: [Item], folders: [Named], collections: [Named], organizations: [Named], unreadable: Int, foldersAreShared: Bool) {
        func sorted<T>(_ list: [T], _ name: KeyPath<T, String>) -> [T] {
            list.sorted { $0[keyPath: name].localizedStandardCompare($1[keyPath: name]) == .orderedAscending }
        }
        self.items = sorted(items, \.name)
        self.folders = sorted(folders, \.name)
        self.collections = sorted(collections, \.name)
        self.organizations = sorted(organizations, \.name)
        self.unreadable = unreadable
        self.foldersAreShared = foldersAreShared
    }

    /// The same vault with some items changed. The order stays until the next copy from the server.
    /// An item changed to nil is gone.
    public func replacing(_ change: (Item) -> Item?) -> Snapshot {
        var changed = self
        changed.items = items.compactMap(change)
        return changed
    }

    /// Folders the item can go to.
    public func folders(for draft: ItemDraft) -> [Named] {
        foldersAreShared ? folders.filter { $0.collectionID == draft.collectionIDs.first } : folders
    }
}

/// Where the app and its AutoFill extension keep one account.
public struct VaultStorage: Sendable {
    let directory: URL
    let keychain: Keychain

    public init(directory: URL, keychain: Keychain) {
        self.directory = directory
        self.keychain = keychain
    }

    private func write(_ data: Data, to name: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var url = directory.appending(path: name)
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: url, options: .atomic)
        #endif
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }

    private func read(_ name: String) throws -> Data? {
        let url = directory.appending(path: name)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Data(contentsOf: url)
    }

    func saveAccount(_ account: Account) throws { try write(JSONEncoder().encode(account), to: "account.json") }
    public func account() throws -> Account? { try read("account.json").map { try JSONDecoder().decode(Account.self, from: $0) } }

    /// The whole answer is sealed again: names of organisations and dates arrive in the clear.
    func saveSync(_ sync: JSON, key: SymmetricKeyPair) throws {
        try write(Data(EncString.encrypt(sync.data(), with: key).description.utf8), to: "vault.sealed")
    }

    func sync(key: SymmetricKeyPair) throws -> JSON? {
        try read("vault.sealed").map { try JSON.parse(EncString(String(decoding: $0, as: UTF8.self)).decrypt(with: key)) }
    }

    /// The identity keys of other members as first seen here.
    func identities() throws -> [String: String] { try read("identities.json").map { try JSONDecoder().decode([String: String].self, from: $0) } ?? [:] }
    func saveIdentities(_ seen: [String: String]) throws { try write(JSONEncoder().encode(seen), to: "identities.json") }

    /// The rule of `Vault.secretRule` once more, still sealed: an account may leave while it is locked, or sign in anew over a lost copy.
    /// In two places, so that taking one away changes nothing. Empty: they differ or cannot be read.
    public func sealedSecretRule() -> Data? {
        do {
            let file = try read("rule.sealed"), key = try keychain.get("rule")
            if let file, let key, file != key { return Data() }
            return file ?? key
        } catch { return Data() }
    }

    var hasWholeSecretRule: Bool { (try? read("rule.sealed")) != nil && (try? keychain.get("rule")) != nil }

    func saveSecretRule(_ sealed: Data) throws {
        try write(sealed, to: "rule.sealed")
        try keychain.set(sealed, for: "rule")
    }

    func erase() throws {
        for name in ["tokens", "biometric", "pin", "remember", "rule"] { try keychain.remove(name) }
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
    }

    /// Nothing of the account stays, and the next one here is a new device to its server.
    public func forget() throws {
        try erase()
        try keychain.remove("device")
    }

    public func deviceID() throws -> String {
        if let data = try keychain.get("device") { return String(decoding: data, as: UTF8.self) }
        let id = UUID().uuidString.lowercased()
        try keychain.set(Data(id.utf8), for: "device")
        return id
    }
}

public actor Vault {
    let storage: VaultStorage
    var account: Account
    var key: SymmetricKeyPair?
    private var contents: (any VaultContents)?
    /// No server knows this vault. Learnt from the sealed copy when it opens.
    private(set) var local = false
    let backend: any Backend
    private var refreshing: Task<Tokens, Error>?
    private var banks: [String: BankList] = [:]
    /// Pulls are numbered as they start: a slow one must not bring back what a later one replaced.
    private var pulls = 0
    private var shownPull = 0
    /// A write went through, but what the server now holds could not be read.
    public private(set) var isBehind = false
    /// The server's date of the last whole sync.
    private var shownRevision = JSON.null
    /// Lies inside the sealed copy, without which nothing opens: whoever can change the files, but has no key, cannot take it out.
    /// What it says is up to the Mac app. `nil`: never set. Empty: it cannot be trusted.
    public private(set) var secretRule: Data?

    public init(storage: VaultStorage, account: Account) throws {
        self.init(storage: storage, account: account, backend: account.server.backend(deviceID: try storage.deviceID()))
    }

    init(storage: VaultStorage, account: Account, backend: any Backend) {
        self.storage = storage
        self.account = account
        self.backend = backend
    }

    // MARK: Signing in

    public enum SignIn: Sendable {
        case done(Vault)
        case twoFactor(providers: [Int], pages: TwoFactorPages)
        case newDevice
    }

    public static func signIn(
        storage: VaultStorage, server: Server, email: String, password: String,
        second: SecondFactor? = nil, newDeviceCode: String? = nil
    ) async throws -> SignIn {
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let server = try await server.identified()
        let backend = server.backend(deviceID: try storage.deviceID())
        let known = try storage.account().flatMap { $0.email == email && $0.server == server ? $0 : nil }
        // Skips the second factor, so it goes only to the server that gave it.
        if known == nil { try storage.keychain.remove("remember") }
        let remembered = try storage.keychain.get("remember").map { SecondFactor.remembered(String(decoding: $0, as: UTF8.self)) }
        switch try await backend.signIn(email: email, password: password, second: second ?? remembered, newDeviceCode: newDeviceCode, known: known) {
        case .twoFactor(let providers, let pages): return .twoFactor(providers: providers, pages: pages)
        case .newDevice: return .newDevice
        case .done(let entry):
            // The keychain outlives a deleted app: a PIN from before must not open this vault.
            for name in ["pin", "biometric"] { try storage.keychain.remove(name) }
            try storage.saveAccount(entry.account)
            try storage.keychain.set(JSONEncoder().encode(entry.tokens), for: "tokens")
            if let remember = entry.remember { try storage.keychain.set(Data(remember.utf8), for: "remember") }
            let vault = try Vault(storage: storage, account: entry.account)
            try await vault.adopt(entry.sync, key: entry.key)
            return .done(vault)
        }
    }

    public static func sendTwoFactorEmail(storage: VaultStorage, server: Server, email: String, password: String) async throws {
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        try await server.backend(deviceID: storage.deviceID()).sendTwoFactorEmail(email: email, password: password)
    }

    /// Saved only once it opens: a bad answer must not replace a good copy.
    func adopt(_ sync: JSON, key: SymmetricKeyPair, local: Bool = false) throws {
        var sync = sync
        // A server has no say in this.
        if !local, sync["local"] != .null { sync["local"] = .null }
        self.local = local
        let cacheKey = backend.cacheKey(key)
        // Signed in where the account was before: what was left of its rule still counts.
        if self.key == nil {
            secretRule = storage.sealedSecretRule().map { Self.secretRule($0, key: cacheKey) } ?? (try? storage.sync(key: cacheKey)).flatMap(Self.secretRule(in:))
        }
        // Nor in this.
        if secretRule != nil || sync["secretRule"] != .null { sync["secretRule"] = secretRule.map { .string(String(decoding: $0, as: UTF8.self)) } ?? .null }
        let opened = try backend.open(sync, key: key, account: account)
        try storage.saveSync(sync, key: cacheKey)
        self.key = key
        contents = opened
        // Not at every sync: the keychain is slow.
        if let secretRule, storage.sealedSecretRule().map({ Self.secretRule($0, key: cacheKey) }) != secretRule { try storage.saveSecretRule(Self.sealed(secretRule, key: cacheKey)) }
    }

    // MARK: Confirming every show and copy

    /// A key for this alone: nothing else sealed in the vault, such as the text of a note, can be put in its place.
    private static func ruleKey(_ key: SymmetricKeyPair) -> SymmetricKeyPair {
        SymmetricKeyPair(enc: KeywardCrypto.hkdf(key.mac, "keyward:rule:enc"), mac: KeywardCrypto.hkdf(key.mac, "keyward:rule:mac"))
    }

    private static func sealed(_ rule: Data, key: SymmetricKeyPair) throws -> Data { try Data(EncString.encrypt(rule, with: ruleKey(key)).description.utf8) }

    private static func secretRule(_ sealed: Data, key: SymmetricKeyPair) -> Data {
        (try? EncString(String(decoding: sealed, as: UTF8.self)).decrypt(with: ruleKey(key))) ?? Data()
    }

    private static func secretRule(in sync: JSON) -> Data? { sync["secretRule"].isNull ? nil : Data((sync["secretRule"].text ?? "").utf8) }

    /// In force at once, even where it cannot be written.
    public func setSecretRule(_ rule: Data) throws {
        let key = try unlocked(key)
        secretRule = rule
        guard let stored = try storage.sync(key: backend.cacheKey(key)) else { throw VaultError.damaged }
        try adopt(stored, key: key, local: local)
    }

    /// `sealed`: what `VaultStorage.sealedSecretRule` gave before the account left.
    public func setSecretRule(sealed: Data) throws { try setSecretRule(Self.secretRule(sealed, key: backend.cacheKey(unlocked(key)))) }

    // MARK: A vault without a server

    /// Everything in the clear looks as after signing in to `model`'s server; that there
    /// is no server is written only inside the sealed copy.
    public static func createLocal(storage: VaultStorage, like model: Account, email: String, password: String) async throws -> Vault {
        let key = try SymmetricKeyPair.generate(), id = UUID().uuidString.lowercased()
        let known = model.server.kind == .bitwarden
        let shell = Account(id: id, email: email.lowercased(), server: known ? model.server : .us, kdf: known ? model.kdf : .pbkdf2(iterations: 600_000),
                            protectedKey: "", privateKey: try EncString.encrypt(Random.bytes(1218), with: key).description)
        let account = try locked(shell, password: password, key: key)
        let vault = try Vault(storage: storage, account: account)
        try storage.saveAccount(account)
        try storage.keychain.set(JSONEncoder().encode(tokens(account)), for: "tokens")
        try await vault.adoptLocal(LocalVault.empty(id: id, email: account.email), key: key)
        return vault
    }

    private static func locked(_ account: Account, password: String, key: SymmetricKeyPair) throws -> Account {
        let lock = try MasterKey.derive(password: password, email: account.email, kdf: account.kdf).stretch()
        return try Account(id: account.id, email: account.email, server: account.server, kdf: account.kdf,
                           protectedKey: EncString.encrypt(key.rawData(), with: lock).description, privateKey: account.privateKey)
    }

    /// Of the usual shape and never sent.
    private static func tokens(_ account: Account) throws -> Tokens {
        let now = Int64(Date.now.timeIntervalSince1970)
        let head: JSON = ["alg": "RS256", "typ": "at+jwt"]
        let body: JSON = ["nbf": .int(now), "exp": .int(now + 7200), "sub": .string(account.id), "email": .string(account.email), "scope": ["api", "offline_access"]]
        return try Tokens(access: [head.data(), body.data(), Random.bytes(256)].map(\.base64URL).joined(separator: "."), refresh: Random.bytes(64).base64URL)
    }

    private func adoptLocal(_ sync: JSON, key: SymmetricKeyPair) throws {
        var sync = sync
        sync["local"] = .bool(true)
        try adopt(sync, key: key, local: true)
    }

    /// Independent copies, sealed with this vault's own key: neither vault can change the other.
    public func copyIn(_ items: [Item], folders: [Snapshot.Named]) throws {
        let key = try unlocked(key)
        guard local, let own = contents as? BitwardenContents, let stored = try storage.sync(key: backend.cacheKey(key)) else { throw VaultError.damaged }
        var copy = LocalVault(sync: stored)
        var places = Dictionary(own.snapshot.folders.map { ($0.name, $0.id) }, uniquingKeysWith: { a, _ in a })
        let present = Set(own.snapshot.items.map { [$0.name, $0.subtitle] })
        for item in items where item.canViewPassword && !present.contains([item.name, item.subtitle]) {
            var draft = ItemDraft(new: item.kind)
            let source = ItemDraft(editing: item)
            draft.name = item.name.isEmpty ? "-" : item.name
            draft.notes = source.notes
            draft.values = source.values
            draft.sites = source.sites
            draft.favorite = source.favorite
            draft.reprompt = source.reprompt
            draft.fields = source.fields.map { CustomField(kind: $0.kind, name: $0.name, value: $0.value) }
            if let name = folders.first(where: { $0.id == item.folderID })?.name {
                if places[name] == nil { places[name] = try copy.call("POST", ["folders"], ["name": .string(own.ring.user.seal(name))])["id"].text }
                draft.folderID = places[name]
            }
            var raw = try copy.call("POST", ["ciphers"], draft.body(ring: own.ring))
            for passkey in item.passkeys {
                guard let id = raw["id"].text, let made = Item(raw: raw, ring: own.ring) else { throw VaultError.damaged }
                raw = try copy.call("PUT", ["ciphers", id], made.body(adding: passkey))
            }
        }
        try adoptLocal(copy.sync, key: key)
    }

    /// Only for a vault without a server: nothing but the lock on its key changes.
    public func changeLocal(password: String) throws {
        guard local else { throw VaultError.damaged }
        let next = try Self.locked(account, password: password, key: unlocked(key))
        try storage.saveAccount(next)
        account = next
    }

    // MARK: Lock

    public var isUnlocked: Bool { contents != nil }

    public func lock() {
        key = nil
        contents = nil
        secretRule = nil
    }

    public func signOut() throws {
        lock()
        try storage.erase()
    }

    public func check(password: String) throws { _ = try backend.key(password: password, account: account) }

    public func unlock(password: String) throws { try unlock(key: backend.key(password: password, account: account)) }

    /// `context` has already been, or will now be, evaluated by the system.
    public func unlock(biometric context: LAContext) throws {
        guard let data = try storage.keychain.get("biometric", context: context) else { throw VaultError.notFound }
        try unlock(key: SymmetricKeyPair(data))
    }

    public func unlock(pin: String) throws {
        guard let data = try storage.keychain.get("pin") else { throw VaultError.notFound }
        var lock = try JSONDecoder().decode(PINLock.self, from: data)
        // The try is spent before the PIN is checked: killing the app does not give it back.
        lock.left -= 1
        if lock.left < 0 {
            try storage.keychain.remove("pin")
            throw VaultError.pinWiped
        }
        try storage.keychain.set(JSONEncoder().encode(lock), for: "pin")
        let key: SymmetricKeyPair
        do { key = try lock.open(pin: pin) } catch CryptoError.macMismatch {
            if lock.left == 0 {
                try storage.keychain.remove("pin")
                throw VaultError.pinWiped
            }
            throw VaultError.wrongPIN(left: lock.left)
        }
        if lock.isOld { lock = try PINLock(pin: pin, key: key) }
        lock.left = PINLock.tries
        try storage.keychain.set(JSONEncoder().encode(lock), for: "pin")
        try unlock(key: key)
    }

    private func unlock(key: SymmetricKeyPair) throws {
        let cacheKey = backend.cacheKey(key)
        guard let sync = try storage.sync(key: cacheKey) else { throw VaultError.damaged }
        contents = try backend.open(sync, key: key, account: account)
        local = sync["local"].flag
        self.key = key
        secretRule = Self.secretRule(in: sync)
        // Two that differ: an older copy was put back in place of one of them.
        if let beside = storage.sealedSecretRule(), Self.secretRule(beside, key: cacheKey) != secretRule { secretRule = Data() }
        // Where one was taken away, both are written again. Unlocking does not fail for it.
        if let secretRule, !storage.hasWholeSecretRule { try? storage.saveSecretRule(Self.sealed(secretRule, key: cacheKey)) }
    }

    public func setBiometric(_ on: Bool) throws {
        if on { try storage.keychain.set(unlocked(key).rawData(), for: "biometric", biometric: true) }
        else { try storage.keychain.remove("biometric") }
    }

    public func setPIN(_ pin: String?) throws {
        if let pin { try storage.keychain.set(JSONEncoder().encode(PINLock(pin: pin, key: unlocked(key))), for: "pin") }
        else { try storage.keychain.remove("pin") }
    }

    /// Does not spend a try: asked only by the owner's settings, never by the lock screen.
    public func isSecret(_ text: String) throws -> Bool {
        if let data = try storage.keychain.get("pin") {
            do { _ = try JSONDecoder().decode(PINLock.self, from: data).open(pin: text); return true } catch CryptoError.macMismatch {}
        }
        do { try check(password: text); return true } catch APIError.badPassword { return false }
    }

    public var hasPIN: Bool { (try? storage.keychain.get("pin")) != nil }

    func unlocked<T>(_ value: T?) throws -> T {
        guard let value else { throw VaultError.locked }
        return value
    }

    // MARK: Reading

    public func snapshot() throws -> Snapshot {
        var snapshot = try unlocked(contents).snapshot
        snapshot.secretRule = secretRule
        return snapshot
    }
    func opened() throws -> any VaultContents { try unlocked(contents) }

    public func item(_ id: String) throws -> Item {
        guard let item = try snapshot().items.first(where: { $0.id == id }) else { throw VaultError.notFound }
        return item
    }

    /// `ifChanged`: asks for a date first, and for the whole vault only when that has moved.
    public func sync(ifChanged: Bool = false) async throws {
        let key = try unlocked(key)
        if local { return }
        pulls += 1
        let pull = pulls
        // Asked before the vault: a change in between is then only pulled twice, never missed.
        let revision = (try? await authorized { try await $0.revision(token: $1) }) ?? .null
        if ifChanged, !isBehind, !revision.isNull, revision == shownRevision { return }
        let fresh = try await authorized { try await $0.sync(token: $1) }
        // Locked while the answer was on its way: the key must not come back.
        guard contents != nil else { throw VaultError.locked }
        guard pull > shownPull else { return }
        try adopt(fresh, key: key)
        shownPull = pull
        shownRevision = revision
        isBehind = false
    }

    /// The site's logo from the vault's own server.
    public func icon(domain: String) async throws -> Data? {
        if local { return try await backend.icon(domain: domain, token: "") }
        return try await authorized { try await $0.icon(domain: domain, token: $1) }
    }

    /// The bank of a card. The server learns only the first three digits, which many banks share.
    public func bank(of item: Item) async throws -> Bank? {
        guard !local, item.kind == .card, let bin = item.value("number").flatMap(Card.bin) else { return nil }
        let prefix = String(String(bin).prefix(3))
        if let list = banks[prefix] { return list.bank(bin) }
        let list = BankList(try await authorized { try await $0.banks(prefix: prefix, token: $1) })
        banks[prefix] = list
        return list.bank(bin)
    }

    public func icon(of bank: Bank) async throws -> Data? {
        try await authorized { try await $0.bankIcon(bank.id, token: $1) }
    }

    /// Downloads and decrypts one attachment.
    public func downloadAttachment(_ attachment: Attachment, cipherID: String) async throws -> Data {
        switch account.server.kind {
        case .bitwarden:
            guard attachment.size <= attachmentSizeLimit else { throw AttachmentError.tooLarge(attachment.size) }
            let json = try await authorized { try await $0.call("GET", ["ciphers", cipherID, "attachment", attachment.id], nil, token: $1) }
            guard let urlString = json["url"].text, let url = URL(string: urlString) else { throw AttachmentError.badUrl }
            let blob = try await Self.downloadRaw(url)
            guard let key = attachment.key else { throw AttachmentError.badFormat }
            return try Self.decryptBlob(blob, key: key)
        case .keyward:
            guard let attachKey = attachment.attachmentKey else { throw AttachmentError.badFormat }
            let blob = try await authorized { _, token in
                guard let kwAPI = (self.backend as? KeywardBackend).map({ $0.api }) else { throw AttachmentError.badFormat }
                return try await kwAPI.getAttachment(itemID: cipherID, aid: attachment.id, token: token)
            }
            let aad = KeywardCrypto.attachmentContext(item: cipherID, attachment: attachment.id)
            return try KeywardCrypto.openAttachment(blob, key: attachKey, aad: aad)
        }
    }

    /// Encrypts and uploads a file, then updates the item. The blob is deleted only when the update surely did not happen.
    public func uploadAttachment(to item: Item, name: String, plainData: Data) async throws {
        guard plainData.count <= keywardAttachmentSizeLimit else { throw AttachmentError.tooLargeToUpload }
        guard !local else { throw APIError.unreachable("") }
        if let api = (backend as? BitwardenBackend)?.api { return try await upload(to: item.id, name: name, plainData, api) }
        guard let kwAPI = (backend as? KeywardBackend).map({ $0.api }) else { return }
        let aid = UUID().uuidString.lowercased()
        let key = SymmetricKey(size: .bits256)
        let aad = KeywardCrypto.attachmentContext(item: item.id, attachment: aid)
        let blob = try KeywardCrypto.sealAttachment(plainData, key: key, aad: aad)
        let keyBase64 = key.withUnsafeBytes { Data($0).base64EncodedString() }
        // 1. PUT blob
        try await authorized { _, token in try await kwAPI.putAttachment(itemID: item.id, aid: aid, blob: blob, token: token) }
        // 2. Update item; on failure, best-effort DELETE blob
        do {
            try await write { contents, call in
                guard let kwContents = contents as? KeywardContents else { throw VaultError.notFound }
                guard let currentItem = contents.snapshot.items.first(where: { $0.id == item.id }) else { throw VaultError.notFound }
                try await kwContents.addAttachment(to: currentItem, id: aid, name: name, size: Int64(plainData.count), keyBase64: keyBase64, call)
            }
        } catch {
            if Self.surelyNotWritten(error) {
                _ = try? await authorized { _, token in try? await kwAPI.deleteAttachmentBlob(itemID: item.id, aid: aid, token: token) }
            }
            throw error
        }
    }

    private func upload(to itemID: String, name: String, _ plain: Data, _ api: BitwardenAPI) async throws {
        try await write { contents, call in
            guard let item = contents.snapshot.items.first(where: { $0.id == itemID }) else { throw VaultError.notFound }
            let sealed = try item.sealedAttachment(name: name, plain)
            let made = try await call("POST", ["ciphers", itemID, "attachment", "v2"], sealed.body)
            guard let aid = made["attachmentId"].text else { throw APIError.unreadable }
            do {
                // 1 is a storage of Azure, which only bitwarden.com uses.
                guard made["fileUploadType"].int ?? 0 == 0 else { throw AttachmentError.badUrl }
                try await self.authorized { _, token in try await api.putAttachment(itemID: itemID, aid: aid, name: sealed.name, blob: sealed.blob, token: token) }
            } catch {
                // Otherwise the item keeps a name with no file behind it. In a task of its own: a cancelled one sends nothing.
                await Task { _ = try? await self.authorized { try await $0.call("DELETE", ["ciphers", itemID, "attachment", aid], nil, token: $1) } }.value
                throw error
            }
        }
    }

    /// A lost answer does not mean a lost write: the item may already name the file, and deleting it then loses it.
    static func surelyNotWritten(_ error: Error) -> Bool {
        switch error {
        case APIError.conflict, APIError.refused, APIError.unauthorized, APIError.badPassword, APIError.badTwoFactor, APIError.rateLimited, APIError.sessionEnded: true
        case is VaultError: true
        default: false
        }
    }

    /// Removes an attachment entry from the item first, then best-effort deletes the blob.
    public func removeAttachment(from item: Item, attachmentID: String) async throws {
        guard account.server.kind == .keyward else {
            return try await write { _, call in _ = try await call("DELETE", ["ciphers", item.id, "attachment", attachmentID], nil) }
        }
        guard let kwAPI = (backend as? KeywardBackend).map({ $0.api }) else { return }
        // 1. Update item
        try await write { contents, call in
            guard let kwContents = contents as? KeywardContents else { throw VaultError.notFound }
            guard let currentItem = contents.snapshot.items.first(where: { $0.id == item.id }) else { throw VaultError.notFound }
            try await kwContents.removeAttachment(from: currentItem, id: attachmentID, call)
        }
        // 2. Best-effort DELETE blob
        _ = try? await authorized { _, token in try? await kwAPI.deleteAttachmentBlob(itemID: item.id, aid: attachmentID, token: token) }
    }

    private static func downloadRaw(_ url: URL) async throws -> Data {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, response) = try await session.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw AttachmentError.badFormat }
            return data
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw APIError.unreachable(error.localizedDescription)
        }
    }

    static func decryptBlob(_ blob: Data, key: SymmetricKeyPair) throws -> Data {
        guard blob.count > 49, blob[0] == 2 else { throw AttachmentError.badFormat }
        let iv  = blob[1..<17]
        let mac = blob[17..<49]
        let ct  = blob[49...]
        return try EncString.symmetric(iv: iv, ct: ct, mac: mac).decrypt(with: key)
    }

    // MARK: Writing

    @discardableResult
    public func save(_ draft: ItemDraft) async throws -> String {
        try await write { try await $0.save(draft.rebased(in: $0), $1) }
    }

    /// Puts a passkey into a login; also how a moved counter is kept.
    public func save(_ passkey: Passkey, in itemID: String) async throws {
        try await write { contents, call in
            guard let item = contents.snapshot.items.first(where: { $0.id == itemID }) else { throw VaultError.notFound }
            try await contents.save(passkey, in: item, call)
        }
    }

    public func remove(passkey credentialID: String, from itemID: String) async throws {
        try await write { contents, call in
            guard let item = contents.snapshot.items.first(where: { $0.id == itemID }) else { throw VaultError.notFound }
            try await contents.remove(passkey: credentialID, from: item, call)
        }
    }

    /// Out of any folder when `folder` is nil.
    public func move(_ itemID: String, to folder: String?) async throws {
        try await write { contents, call in
            guard let item = contents.snapshot.items.first(where: { $0.id == itemID }) else { throw VaultError.notFound }
            var draft = ItemDraft(editing: item)
            draft.folderID = folder
            _ = try await contents.save(draft, call)
        }
    }

    /// Whether an item can go from one vault to another: only keyward's own server does it without a copy.
    public nonisolated var movesBetweenVaults: Bool { backend is KeywardBackend }

    /// Among the personal ones when `collection` is nil. What has moved stays moved when a later one is refused.
    public func move(_ itemIDs: [String], toCollection collection: String?) async throws {
        do {
            try await write { contents, call in
                let items = Dictionary(contents.snapshot.items.map { ($0.id, $0) }) { a, _ in a }
                for id in itemIDs {
                    guard let item = items[id] else { throw VaultError.notFound }
                    // Begun anew after a conflict: the first ones are there already.
                    if item.collectionIDs != [collection].compactMap({ $0 }) { try await contents.move(item, toCollection: collection, call) }
                }
            }
        } catch {
            do { try await sync() } catch { isBehind = true }
            throw error
        }
    }

    public func rename(_ itemID: String, to name: String) async throws {
        try await write { contents, call in
            guard let item = contents.snapshot.items.first(where: { $0.id == itemID }) else { throw VaultError.notFound }
            var draft = ItemDraft(editing: item)
            draft.name = name
            _ = try await contents.save(draft, call)
        }
    }

    public func trash(_ id: String) async throws { try await write { try await $0.trash(id, $1) } }
    public func restore(_ id: String) async throws { try await write { try await $0.restore(id, $1) } }
    public func deleteForever(_ id: String) async throws { try await write { try await $0.deleteForever(id, $1) } }
    public func add(_ entries: [VaultFile.Entry]) async throws { try await write { try await $0.add(entries, $1) } }
    public func createFolder(_ name: String) async throws { try await write { _ = try await $0.createFolder(name, $1) } }
    public func renameFolder(_ id: String, to name: String) async throws { try await write { try await $0.renameFolder(id, to: name, $1) } }
    public func deleteFolder(_ id: String) async throws { try await write { try await $0.deleteFolder(id, $1) } }

    /// `collection`: the name of its first collection. Returns the organization's id.
    public func createOrganization(_ name: String, collection: String) async throws -> String {
        if local { throw APIError.unreachable("") }
        return try await write { try await $0.createOrganization(name, collection: collection, email: account.email, $1) }
    }

    /// With everything in it, for all its members.
    public func deleteOrganization(_ id: String, password: String, code: String? = nil) async throws {
        if local { throw APIError.unreachable("") }
        let hash = try passwordHash(password)
        try await write { try await $0.deleteOrganization(id, passwordHash: hash, code: code, $1) }
    }

    private func applyLocal(_ method: String, _ path: [String], _ body: JSON?) throws -> JSON {
        let key = try unlocked(key)
        guard let stored = try storage.sync(key: backend.cacheKey(key)) else { throw VaultError.damaged }
        var copy = LocalVault(sync: stored)
        let answer = try copy.call(method, path, body)
        try adoptLocal(copy.sync, key: key)
        return answer
    }

    func write<T: Sendable>(_ work: (any VaultContents, Call) async throws -> T) async throws -> T {
        if local { return try await work(unlocked(contents)) { try await self.applyLocal($0, $1, $2) } }
        let send: Call = { method, path, body in
            try await self.authorized { try await $0.call(method, path, body, token: $1) }
        }
        let writes = Writes()
        let call: Call = { method, path, body in
            let answer = try await send(method, path, body)
            if method != "GET" { await writes.note(Done(method: method, path: path, answer: answer)) }
            return answer
        }
        let result: T
        do { result = try await work(unlocked(contents), call) } catch APIError.conflict {
            try await sync()
            result = try await work(unlocked(contents), call)
        }
        // The write is done: failing here would make a person save it twice.
        do {
            if !isBehind, let change = try await unlocked(contents).change(after: writes.all, send) { try apply(change) } else { try await sync() }
        } catch { isBehind = true }
        return result
    }

    private actor Writes {
        private(set) var all: [Done] = []
        func note(_ done: Done) { all.append(done) }
    }

    private func apply(_ change: @Sendable (inout JSON) -> Void) throws {
        let key = try unlocked(key)
        guard contents != nil, var copy = try storage.sync(key: backend.cacheKey(key)) else { throw VaultError.locked }
        change(&copy)
        try adopt(copy, key: key)
        // A pull that began before this write may bring the old value.
        pulls += 1
        shownPull = pulls
    }

    // MARK: Tokens

    func authorized<T: Sendable>(_ work: @Sendable (any Backend, String) async throws -> T) async throws -> T {
        let tokens = try await freshTokens(after: nil)
        do { return try await work(backend, tokens.access) } catch APIError.unauthorized {
            return try await work(backend, freshTokens(after: tokens).access)
        }
    }

    /// One refresh at a time: a rotated refresh token works once.
    func freshTokens(after rejected: Tokens?) async throws -> Tokens {
        if let refreshing { return try await refreshing.value }
        guard let data = try storage.keychain.get("tokens") else { throw APIError.sessionEnded }
        let stored = try JSONDecoder().decode(Tokens.self, from: data)
        if !stored.spent(), stored.access != rejected?.access { return stored }
        let task = Task { [backend, storage] in
            let next = try await backend.refresh(stored)
            // Signed out while the answer was on its way: the session must not come back.
            guard try storage.keychain.get("tokens") == data else { throw VaultError.locked }
            try storage.keychain.set(JSONEncoder().encode(next), for: "tokens")
            return next
        }
        refreshing = task
        defer { refreshing = nil }
        return try await task.value
    }
}
