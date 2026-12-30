#if DEBUG
import Foundation

/// A vault of invented items, for looking at the screens without an account. Debug builds only.
extension Vault {
    /// `aged`: when the password of an item was changed. `files` and `shared` go by the item's name: a vault without a server can take neither through its usual writes.
    public static func createDemo(storage: VaultStorage, email: String, password: String, file: Data, files: [String: [(name: String, size: Int64)]],
                                  organization: String, collection: String, shared: Set<String>, trashed: Set<String>, aged: [String: String] = [:]) async throws -> Vault {
        let model = try Account(id: "", email: email, server: Server(selfHosted: "https://vault.example.com"), kdf: .pbkdf2(iterations: 600_000), protectedKey: "", privateKey: nil)
        let vault = try await createLocal(storage: storage, like: model, email: email, password: password)
        let entries = try VaultFile.read(file)
        try await vault.add(entries.filter { !shared.contains($0.draft.name) })
        for item in try await vault.snapshot().items where trashed.contains(item.name) { try await vault.trash(item.id) }
        try await vault.furnish(files, organization: organization, collection: collection, shared: entries.map(\.draft).filter { shared.contains($0.name) }, aged: aged)
        return vault
    }

    private func furnish(_ files: [String: [(name: String, size: Int64)]], organization: String, collection: String, shared: [ItemDraft], aged: [String: String]) throws {
        guard let key, var sync = try storage.sync(key: backend.cacheKey(key)) else { throw VaultError.locked }
        let owner = try RSAPrivateKey.generate(), common = try SymmetricKeyPair.generate(), id = "demo-organization", shelf = "demo-collection"
        var profile = sync["profile"]
        profile["privateKey"] = .string(try EncString.encrypt(owner.pkcs8(), with: key).description)
        profile["organizations"] = [["id": .string(id), "name": .string(organization), "key": .string(try EncString.encrypt(common.rawData(), to: owner).description), "type": 0, "status": 2, "enabled": true]]
        sync["profile"] = profile
        sync["collections"] = [["id": .string(shelf), "organizationId": .string(id), "name": .string(try common.seal(collection)), "readOnly": false, "hidePasswords": false]]
        let ring = KeyRing(user: key, profile: profile)
        var ciphers = sync["ciphers"].array
        for draft in shared {
            var own = ItemDraft(new: draft.kind, organizationID: id, collectionIDs: [shelf])
            (own.name, own.notes, own.values, own.sites) = (draft.name, draft.notes, draft.values, draft.sites)
            var raw = try own.body(ring: ring)
            raw["id"] = .string(UUID().uuidString.lowercased())
            raw["organizationId"] = .string(id)
            raw["collectionIds"] = [.string(shelf)]
            raw["revisionDate"] = "2026-06-01T10:00:00.000Z"
            raw["creationDate"] = raw["revisionDate"]
            ciphers.append(raw)
        }
        sync["ciphers"] = .array(try ciphers.map { cipher in
            let own = try ring.key(for: cipher)
            guard let name = cipher["name"].text.flatMap(own.open) else { return cipher }
            var cipher = cipher
            if let date = aged[name] { cipher["login"]["passwordRevisionDate"] = .string(date) }
            guard let held = files[name] else { return cipher }
            cipher["attachments"] = .array(try held.map { file in
                ["id": .string(UUID().uuidString.lowercased()), "fileName": .string(try own.seal(file.name)), "size": .string(String(file.size)), "url": "https://vault.example.com/none"]
            })
            return cipher
        })
        try adopt(sync, key: key, local: true)
    }
}
#endif
