import CryptoKit
import Foundation

/// An item as keyward-server gives it: one sealed blob, opened anew for every
/// question so no plaintext stays around.
struct KeywardRecord: ItemRecord {
    /// Payload names with a place of their own; anything else is shown as a field.
    static let known: Set<String> = ["name", "notes", "url", "urls", "fields", "passkeys", "password_history",
                                             "reprompt", "schema_version", "tags", "folder_id"]

    let raw: JSON
    let vaultID: String
    let type: String
    let kind: ItemKind
    let id: String
    let key: SymmetricKey

    func payload() -> JSON? {
        guard let blob = raw["data_enc"].text,
              let data = try? KeywardCrypto.open(blob, key: key, aad: KeywardCrypto.itemContext(vault: vaultID, item: id, type: type)),
              let payload = try? JSON.exact(data), payload.isObject else { return nil }
        return payload
    }

    static func uris(_ payload: JSON) -> [String] { ([payload["url"]] + payload["urls"].array).compactMap(\.text) }

    static func fields(_ payload: JSON, kind: ItemKind) -> [CustomField] {
        let own = Set(kind.fieldNames.map(wire))
        guard case .object(let all) = payload else { return [] }
        let extra = all.keys.filter { !own.contains($0) && !known.contains($0) }.sorted().compactMap { name -> CustomField? in
            guard let value = all[name]!.plain else { return nil }
            var field = CustomField(kind: .hidden, name: name, value: value)
            field.raw = ["key": .string(name), "value": all[name]!]
            return field
        }
        return extra + payload["fields"].array.map { raw in
            var field = CustomField(kind: raw["type"].text == "boolean" ? .boolean : raw["type"].text == "hidden" ? .hidden : .text,
                                    name: raw["name"].text ?? "", value: raw["value"].plain ?? "")
            field.raw = raw
            return field
        }
    }

    func value(_ field: String) -> String? { payload()?[Self.wire(field)].plain }
    var notes: String? { payload()?["notes"].text }
    var fields: [CustomField] { payload().map { Self.fields($0, kind: kind) } ?? [] }
    var passkeys: [Passkey] { payload()?["passkeys"].array.compactMap { Passkey(record: $0) { $0 } } ?? [] }
    var passwordHistory: [(password: String, date: String)] {
        payload()?["password_history"].array.compactMap { entry in entry["password"].text.map { ($0, entry["replaced_at"].text ?? "") } } ?? []
    }

    /// The server keeps no such date, and like the desktop none is guessed from the history.
    var passwordChanged: String? { nil }

    var attachments: [Attachment] {
        guard let list = payload()?["attachments"].array, !list.isEmpty else { return [] }
        return list.compactMap { entry in
            guard let aid = entry["id"].text,
                  let name = entry["name"].text,
                  let keyB64 = entry["key"].text,
                  let keyData = Data(base64Encoded: keyB64),
                  keyData.count == 32,
                  let size = entry["size"].int else { return nil }
            return Attachment(id: aid, fileName: name, size: Int64(size), attachmentKey: SymmetricKey(data: keyData))
        }
    }

    /// `cardholderName` is `cardholder_name` there, as every name in its API.
    static func wire(_ field: String) -> String {
        field.reduce(into: "") { $0 += $1.isUppercase ? "_" + $1.lowercased() : String($1) }
    }
}

extension ItemKind {
    var keyward: String {
        switch self {
        case .login: "login"
        case .note: "note"
        case .card: "card"
        case .identity: "identity"
        case .sshKey: "ssh_key"
        }
    }
}

extension JSON {
    /// A single value as text; nil for lists, objects and nothing.
    var plain: String? {
        switch self {
        case .string(let v): v
        case .int(let v): String(v)
        case .double(let v): String(v)
        case .bool(let v): String(v)
        default: nil
        }
    }

    /// Names as they are: a payload may hold names a person chose.
    static func exact(_ data: Data) throws -> JSON { data.isEmpty ? .null : try JSONDecoder().decode(JSON.self, from: data) }
}

extension Item {
    /// A type this app has no form for is shown as a note with fields, and keeps its type.
    init?(keyward raw: JSON, in vault: KeywardContents.Place) {
        guard let id = raw["id"].text, let type = raw["item_type"].text else { return nil }
        let kind = ItemKind.allCases.first { $0.keyward == type } ?? .note
        let record = KeywardRecord(raw: raw, vaultID: vault.id, type: type, kind: kind, id: id, key: vault.key(ofVersion: raw["key_version"]))
        guard let payload = record.payload() else { return nil }
        self.init(
            id: id, kind: kind, name: payload["name"].text ?? payload["username"].text ?? "",
            subtitle: Item.subtitle(kind) { payload[KeywardRecord.wire($0)].plain },
            sites: KeywardRecord.uris(payload).map { SavedSite($0) }, organizationID: vault.isPersonal ? nil : vault.organizationID, folderID: raw["folder_id"].text,
            collectionIDs: vault.isPersonal ? [] : [vault.id], isFavorite: raw["favorite"].flag, isTrashed: raw["deleted_at"].text != nil,
            needsReprompt: payload["reprompt"].flag, canEdit: !vault.readOnly, canViewPassword: true,
            hasTOTP: kind == .login && payload["totp"].text?.isEmpty == false, hasPasskey: !payload["passkeys"].array.isEmpty,
            changed: raw["revision_date"].text ?? "", record: record)
    }

    func keyward() throws -> KeywardRecord {
        guard let record = record as? KeywardRecord else { throw VaultError.notFound }
        return record
    }

    private func openPayload() throws -> JSON {
        guard let payload = try keyward().payload() else { throw VaultError.damaged }
        return payload
    }

    fileprivate static func payload(of item: Item?) throws -> JSON { try item?.openPayload() ?? [:] }

    /// The item with a passkey put in: one for the same site and user is replaced.
    func payload(adding passkey: Passkey) throws -> JSON {
        guard kind == .login else { throw VaultError.passkeyNeedsLogin }
        var payload = try openPayload()
        let kept = payload["passkeys"].array.filter { record in
            guard let old = Passkey(record: record, decrypt: { $0 }) else { return true }
            return old.credentialID != passkey.credentialID && !(old.rpID == passkey.rpID && old.userHandle == passkey.userHandle)
        }
        payload["passkeys"] = .array(kept + [try passkey.record { $0 }])
        if payload["username"].text == nil, let name = passkey.userName, !name.isEmpty { payload["username"] = .string(name) }
        return payload
    }

    func payload(removing credentialID: String) throws -> JSON {
        var payload = try openPayload()
        payload["passkeys"] = .array(payload["passkeys"].array.filter { Passkey(record: $0) { $0 }?.credentialID != credentialID })
        return payload
    }
}

extension ItemDraft {
    func payload(now: Date = .now) throws -> JSON {
        var payload = try Item.payload(of: original)
        func put(_ name: String, _ value: String) {
            if (payload[name].plain ?? "") != value { payload[name] = value.isEmpty ? .null : .string(value) }
        }
        put("name", try checkedName())
        put("notes", notes)
        if reprompt || payload["reprompt"].flag { payload["reprompt"] = .bool(reprompt) }

        for field in kind.fieldNames {
            let value = values[field] ?? ""
            if kind == .login, field == "password", let old = payload["password"].text, old != value {
                let date = now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true))
                payload["password_history"] = .array(Array(([["password": .string(old), "replaced_at": .string(date)]]
                    + payload["password_history"].array).prefix(joined == nil ? 5 : .max)))
            }
            put(KeywardRecord.wire(field), value)
        }
        if kind == .login {
            let uris = sites.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            put("url", uris.first ?? "")
            if uris.count > 1 || !payload["urls"].array.isEmpty { payload["urls"] = .array(uris.dropFirst().map(JSON.string)) }
        }

        if !removedPasskeys.isEmpty {
            payload["passkeys"] = .array(payload["passkeys"].array.filter { record in
                Passkey(record: record) { $0 }.map { !removedPasskeys.contains($0.credentialID) } ?? true
            })
        }
        if forgetsHistory { payload["password_history"] = [] }
        if let joined, kind == .login {
            if !joined.passkeys.isEmpty { payload["passkeys"] = .array(payload["passkeys"].array + joined.passkeys) }
            if !joined.history.isEmpty {
                let old = joined.history.map { JSON.object(["password": .string($0.password), "replaced_at": .string($0.date)]) }
                payload["password_history"] = .array(MergedIn.ordered(payload["password_history"].array + old, by: "replaced_at"))
            }
        }

        if original == nil, kind == .login {
            if !passkeys.isEmpty { payload["passkeys"] = .array(try passkeys.map { try $0.record { $0 } }) }
            if !passwordHistory.isEmpty {
                payload["password_history"] = .array(passwordHistory.map { ["password": .string($0.password), "replaced_at": .string($0.date)] })
            }
        }

        let known = original?.fields ?? []
        // Fields that sit in the payload under their own name stay there unless renamed or removed.
        let inPlace = fields.filter { $0.raw?["key"].text == $0.name }
        for field in known {
            if let name = field.raw?["key"].text, !inPlace.contains(where: { $0.name == name }) { payload[name] = .null }
        }
        for field in inPlace where !known.contains(field) { payload[field.name] = .string(field.value) }
        let listed = fields.filter { $0.raw?["key"].text != $0.name || $0.name.isEmpty }.map { field -> JSON in
            if let raw = field.raw, known.contains(field) { return raw }
            var out = field.raw?["key"].text == nil ? field.raw ?? [:] : [:]
            out["name"] = .string(field.name)
            out["type"] = .string(field.kind == .boolean ? "boolean" : field.kind == .hidden ? "hidden" : "text")
            out["value"] = .string(field.value)
            return out
        }
        if !listed.isEmpty || !payload["fields"].array.isEmpty { payload["fields"] = .array(listed) }
        return payload
    }
}
