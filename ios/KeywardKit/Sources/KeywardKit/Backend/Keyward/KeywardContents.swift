import CryptoKit
import Foundation

/// A keyward-server vault, shown the way the app thinks: the personal default
/// vault is "mine", every other vault is a collection of its organisation.
struct KeywardContents: VaultContents {
    struct Place: Sendable {
        let id: String
        let organizationID: String
        let key: SymmetricKey
        let keyVersion: JSON
        let isPersonal: Bool
        let readOnly: Bool
        let sealedName: String?
        /// The key before the last change, while some of the contents are still sealed with it.
        var previousKey: SymmetricKey?
        /// Someone who lost the access may still know the key.
        var needsNewKey = false

        func key(ofVersion version: JSON) -> SymmetricKey {
            guard let previousKey, let version = version.int, let current = keyVersion.int, version < current else { return key }
            return previousKey
        }
    }

    let raw: JSON
    let vaults: [String: Place]
    let organizationKeys: [String: SymmetricKey]
    let keys: KeywardKeys
    let userID: String

    init(raw: JSON, keys: KeywardKeys, userID: String) {
        self.raw = raw
        self.keys = keys
        self.userID = userID
        let privateKey = keys.agreement
        var organizationKeys: [String: SymmetricKey] = [:]
        for organization in raw["orgs"].array {
            guard let id = organization["id"].text, let sealed = organization["wrapped_org_key"].text else { continue }
            organizationKeys[id] = try? KeywardCrypto.openSealed(sealed, privateKey: privateKey)
        }
        self.organizationKeys = organizationKeys
        let personal = Set(raw["orgs"].array.filter { $0["is_personal"].flag }.compactMap { $0["id"].text })
        var vaults: [String: Place] = [:]
        for vault in raw["vaults"].array {
            guard let id = vault["id"].text, let organization = vault["org_id"].text, let sealed = vault["wrapped_vault_key"].text,
                  let key = try? KeywardCrypto.openSealed(sealed, privateKey: privateKey) else { continue }
            vaults[id] = Place(id: id, organizationID: organization, key: key, keyVersion: vault["key_version"],
                               isPersonal: vault["is_default"].flag && personal.contains(organization),
                               readOnly: vault["role"].text != "write", sealedName: vault["name_enc"].text,
                               previousKey: vault["previous_key_enc"].text.flatMap { try? KeywardCrypto.open($0, key: key) }.map { SymmetricKey(data: $0) },
                               needsNewKey: vault["needs_rotation"].flag)
        }
        self.vaults = vaults
    }

    func name(_ sealed: String?, _ key: SymmetricKey?) -> String? {
        guard let sealed, let key, let data = try? KeywardCrypto.open(sealed, key: key) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    var snapshot: Snapshot {
        let stored = raw["items"].array
        let items = stored.compactMap { raw in raw["vault_id"].text.flatMap { vaults[$0] }.flatMap { Item(keyward: raw, in: $0) } }
        let shared = vaults.values.filter { !$0.isPersonal }
        let managed = Set(raw["orgs"].array.filter { ["owner", "admin"].contains($0["role"].text) }.compactMap { $0["id"].text })
        return Snapshot(
            items: items,
            folders: raw["folders"].array.compactMap { folder in
                guard let id = folder["id"].text, let vault = folder["vault_id"].text.flatMap({ vaults[$0] }),
                      let name = name(folder["name_enc"].text, vault.key) ?? name(folder["name_enc"].text, vault.previousKey) else { return nil }
                return .init(id: id, name: name, organizationID: vault.isPersonal ? nil : vault.organizationID,
                             readOnly: vault.readOnly, collectionID: vault.isPersonal ? nil : vault.id)
            },
            collections: shared.compactMap { vault in
                name(vault.sealedName, vault.key).map { .init(id: vault.id, name: $0, organizationID: vault.organizationID, readOnly: vault.readOnly,
                                                                  isDeletable: managed.contains(vault.organizationID)) }
            },
            organizations: raw["orgs"].array.compactMap { organization in
                guard let id = organization["id"].text, !organization["is_personal"].flag,
                      let name = name(organization["name_enc"].text, organizationKeys[id]) else { return nil }
                return .init(id: id, name: name, organizationID: nil, readOnly: false, isOwned: organization["role"].text == "owner",
                             isManaged: managed.contains(id), makesCollections: managed.contains(id))
            },
            unreadable: stored.count - items.count, foldersAreShared: true)
    }

    // MARK: Writing

    func createOrganization(_ name: String, collection: String, email: String, _ call: Call) async throws -> String {
        let id = UUID().uuidString.lowercased(), key = SymmetricKey(size: .bits256), vaultKey = SymmetricKey(size: .bits256)
        _ = try await call("POST", ["orgs"], [
            "org_id": .string(id), "vault_id": .string(UUID().uuidString.lowercased()),
            "name_enc": .string(KeywardCrypto.seal(Data(name.utf8), key: key)), "org_key_sealed": .string(KeywardCrypto.seal(key, to: keys.agreement.publicKey)),
            "vault_name_enc": .string(KeywardCrypto.seal(Data(collection.utf8), key: vaultKey)), "default_vault_key_sealed": .string(KeywardCrypto.seal(vaultKey, to: keys.agreement.publicKey)),
        ])
        return id
    }

    func deleteOrganization(_ id: String, passwordHash: String, code: String?, _ call: Call) async throws {
        _ = try await call("DELETE", ["orgs", id], ["auth_hash": .string(passwordHash), "second_factor_code": JSON(code)])
    }

    private func vault(_ id: String?) throws -> Place {
        guard let vault = id.map({ vaults[$0] }) ?? vaults.values.first(where: \.isPersonal) else { throw VaultError.noKeyForItem }
        return vault
    }

    private func body(_ payload: JSON, id: String, type: String, in vault: Place) throws -> JSON {
        let context = KeywardCrypto.itemContext(vault: vault.id, item: id, type: type)
        return ["vault_id": .string(vault.id), "item_type": .string(type), "key_version": vault.keyVersion,
                "data_enc": .string(try KeywardCrypto.seal(payload.data(), key: vault.key, aad: context))]
    }

    /// The server replaces the whole item, so what this app does not touch is sent back with it.
    private func replace(_ item: Item, _ payload: JSON, favorite: Bool, folderID: String?, _ call: Call) async throws {
        let record = try item.keyward()
        var body = try body(payload, id: item.id, type: record.type, in: vault(record.vaultID))
        for name in ["meta", "blind_idx", "revision_date"] { body[name] = record.raw[name] }
        body["favorite"] = .bool(favorite)
        body["folder_id"] = JSON(folderID)
        _ = try await call("PUT", ["items", item.id], body)
    }

    func save(_ draft: ItemDraft, _ call: Call) async throws -> String {
        let payload = try draft.payload()
        if let original = draft.original {
            guard draft.collectionIDs == original.collectionIDs else { throw VaultError.noKeyForItem }
            try await replace(original, payload, favorite: draft.favorite, folderID: draft.folderID, call)
            return original.id
        }
        // Waiting for access there: it must not land among the personal ones.
        guard draft.organizationID == nil || !draft.collectionIDs.isEmpty else { throw VaultError.noKeyForItem }
        let id = UUID().uuidString.lowercased()
        var body = try body(payload, id: id, type: draft.kind.keyward, in: vault(draft.collectionIDs.first))
        body["item_id"] = .string(id)
        body["favorite"] = .bool(draft.favorite)
        body["folder_id"] = JSON(draft.folderID)
        _ = try await call("POST", ["items"], body)
        return id
    }

    func save(_ passkey: Passkey, in item: Item, _ call: Call) async throws {
        try await replace(item, item.payload(adding: passkey), favorite: item.isFavorite, folderID: item.folderID, call)
    }

    func remove(passkey credentialID: String, from item: Item, _ call: Call) async throws {
        try await replace(item, item.payload(removing: credentialID), favorite: item.isFavorite, folderID: item.folderID, call)
    }

    func move(_ item: Item, toCollection id: String?, _ call: Call) async throws {
        let record = try item.keyward(), target = try vault(id)
        guard let payload = record.payload() else { throw VaultError.damaged }
        var body = try body(payload, id: item.id, type: record.type, in: target)
        body["item_type"] = nil
        body["revision_date"] = record.raw["revision_date"]
        _ = try await call("POST", ["items", item.id, "move"], body)
    }

    func trash(_ id: String, _ call: Call) async throws { _ = try await call("DELETE", ["items", id], nil) }
    func restore(_ id: String, _ call: Call) async throws { _ = try await call("POST", ["items", id, "restore"], nil) }
    func deleteForever(_ id: String, _ call: Call) async throws { _ = try await call("DELETE", ["items", id, "hard"], nil) }

    func createFolder(_ name: String, _ call: Call) async throws -> String {
        let vault = try vault(nil)
        let made = try await call("POST", ["folders"], ["vault_id": .string(vault.id), "name_enc": .string(KeywardCrypto.seal(Data(name.utf8), key: vault.key))])
        guard let id = made["id"].text else { throw APIError.unreadable }
        return id
    }

    func add(_ entries: [VaultFile.Entry], _ call: Call) async throws { try await addEach(entries, call) }

    // MARK: Attachments

    /// Exposed for testing only: the SymmetricKey for a vault by its id.
    func vaultKey(for vaultID: String) -> SymmetricKey? { vaults[vaultID]?.key }

    func addAttachment(to item: Item, id: String, name: String, size: Int64, keyBase64: String, _ call: Call) async throws {
        let record = try item.keyward()
        guard var payload = record.payload() else { throw VaultError.damaged }
        var list = payload["attachments"].array
        list.append(["id": .string(id), "name": .string(name), "size": .int(Int64(size)), "key": .string(keyBase64)])
        payload["attachments"] = .array(list)
        try await replace(item, payload, favorite: item.isFavorite, folderID: item.folderID, call)
    }

    func removeAttachment(from item: Item, id: String, _ call: Call) async throws {
        let record = try item.keyward()
        guard var payload = record.payload() else { throw VaultError.damaged }
        payload["attachments"] = .array(payload["attachments"].array.filter { $0["id"].text != id })
        try await replace(item, payload, favorite: item.isFavorite, folderID: item.folderID, call)
    }

    func renameFolder(_ id: String, to name: String, _ call: Call) async throws {
        guard let folder = raw["folders"].array.first(where: { $0["id"].text == id }) else { throw VaultError.notFound }
        let vault = try vault(folder["vault_id"].text)
        _ = try await call("PUT", ["folders", id], ["name_enc": .string(KeywardCrypto.seal(Data(name.utf8), key: vault.key)),
                                                    "revision_date": folder["revision_date"]])
    }

    func deleteFolder(_ id: String, _ call: Call) async throws { _ = try await call("DELETE", ["folders", id], nil) }
}
