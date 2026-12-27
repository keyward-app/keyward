import Foundation

/// What a finished sign-in leaves behind.
struct Entry: Sendable {
    let account: Account
    let tokens: Tokens
    /// Skips the second factor on this device next time.
    let remember: String?
    let key: SymmetricKeyPair
    let sync: JSON
}

enum SignInStep: Sendable {
    case done(Entry)
    case twoFactor(providers: [Int], pages: TwoFactorPages)
    case newDevice
}

/// One kind of vault server: how it signs in, how its keys are derived, what its
/// answers mean. `Vault` keeps the lock, the storage and the tokens, and knows
/// nothing of any server's protocol.
protocol Backend: Sendable {
    /// `known`: the account last signed in here, to notice weakened key settings.
    func signIn(email: String, password: String, second: SecondFactor?, newDeviceCode: String?, known: Account?) async throws -> SignInStep
    func sendTwoFactorEmail(email: String, password: String) async throws
    func refresh(_ tokens: Tokens) async throws -> Tokens
    func sync(token: String) async throws -> JSON
    /// Changes whenever anything in the vault does. Null from a server that keeps none.
    func revision(token: String) async throws -> JSON
    func call(_ method: String, _ path: [String], _ body: JSON?, token: String) async throws -> JSON
    /// The server's own icon service, so no third party learns which sites are in the vault.
    func icon(domain: String, token: String) async throws -> Data?
    /// Banks by the first three digits of their cards. Null from a server that keeps no such list.
    func banks(prefix: String, token: String) async throws -> JSON
    func bankIcon(_ id: String, token: String) async throws -> Data?

    /// Where the account is signed in, as far as this server tells.
    func sessions(token: String) async throws -> [Session]
    /// Ends these sessions only. Never called unless `endsOneSession`.
    func endSessions(_ ids: [String], token: String) async throws
    var endsOneSession: Bool { get }

    /// The key a password opens, without the network. `APIError.badPassword` when it does not.
    func key(password: String, account: Account) throws -> SymmetricKeyPair
    /// What the copy on this device is sealed with.
    func cacheKey(_ key: SymmetricKeyPair) -> SymmetricKeyPair
    func open(_ sync: JSON, key: SymmetricKeyPair, account: Account) throws -> any VaultContents
}

extension Server {
    func backend(deviceID: String) -> any Backend {
        switch kind {
        case .bitwarden: BitwardenBackend(server: self, deviceID: deviceID)
        case .keyward: KeywardBackend(server: self, deviceID: deviceID)
        }
    }
}

/// An authorized request to the vault's server.
typealias Call = @Sendable (_ method: String, _ path: [String], _ body: JSON?) async throws -> JSON

/// A write the server has done, with its answer.
struct Done: Sendable {
    let method: String
    let path: [String]
    let answer: JSON
}

extension Backend {
    func revision(token: String) async throws -> JSON { .null }
    func sessions(token: String) async throws -> [Session] { [] }
    func endSessions(_ ids: [String], token: String) async throws { throw APIError.status(404) }
    var endsOneSession: Bool { false }
}

/// An unlocked vault as one server keeps it. Writes only send: `Vault` brings the copy up to date after them.
protocol VaultContents: Sendable {
    /// What the writes changed in the copy, or nil when only a whole sync can tell.
    func change(after writes: [Done], _ call: Call) async throws -> (@Sendable (inout JSON) -> Void)?

    var snapshot: Snapshot { get }

    /// Returns the item's id.
    func save(_ draft: ItemDraft, _ call: Call) async throws -> String
    func save(_ passkey: Passkey, in item: Item, _ call: Call) async throws
    func remove(passkey credentialID: String, from item: Item, _ call: Call) async throws
    /// To another collection, or among the personal ones when it is nil. Files go with the item.
    func move(_ item: Item, toCollection id: String?, _ call: Call) async throws
    func trash(_ id: String, _ call: Call) async throws
    func restore(_ id: String, _ call: Call) async throws
    func deleteForever(_ id: String, _ call: Call) async throws
    /// Returns the folder's id.
    @discardableResult func createFolder(_ name: String, _ call: Call) async throws -> String
    /// Many new personal items at once. A folder is found by name or made.
    func add(_ entries: [VaultFile.Entry], _ call: Call) async throws
    func renameFolder(_ id: String, to name: String, _ call: Call) async throws
    func deleteFolder(_ id: String, _ call: Call) async throws

    /// With one collection to begin with. Returns the organization's id.
    func createOrganization(_ name: String, collection: String, email: String, _ call: Call) async throws -> String
    func deleteOrganization(_ id: String, passwordHash: String, code: String?, _ call: Call) async throws
}

extension VaultContents {
    func move(_ item: Item, toCollection id: String?, _ call: Call) async throws { throw VaultError.notFound }

    func change(after writes: [Done], _ call: Call) async throws -> (@Sendable (inout JSON) -> Void)? { nil }

    /// One by one: for a server without an import of its own.
    func addEach(_ entries: [VaultFile.Entry], _ call: Call) async throws {
        var places = personalFolders
        for entry in entries {
            var draft = entry.draft
            if let name = entry.folder {
                if places[name] == nil { places[name] = try await createFolder(name, call) }
                draft.folderID = places[name]
            }
            _ = try await save(draft, call)
        }
    }

    var personalFolders: [String: String] {
        Dictionary(snapshot.folders.filter { $0.organizationID == nil }.map { ($0.name, $0.id) }) { a, _ in a }
    }
}
