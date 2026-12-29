import CryptoKit
import Foundation

/// A cipher as Bitwarden's API gives it: every value sealed on its own.
struct BitwardenRecord: ItemRecord {
    let kind: ItemKind
    let raw: JSON
    let key: SymmetricKeyPair

    func value(_ field: String) -> String? { raw[kind.part][field].text.flatMap(key.open) }
    var notes: String? { raw["notes"].text.flatMap(key.open) }

    var passkeys: [Passkey] {
        raw["login"]["fido2Credentials"].array.compactMap { Passkey(record: $0, decrypt: key.open) }
    }

    var fields: [CustomField] {
        raw["fields"].array.map { field in
            var out = CustomField(kind: field["type"].int.flatMap(CustomField.Kind.init) ?? .text,
                                  name: field["name"].text.flatMap(key.open) ?? "",
                                  value: field["value"].text.flatMap(key.open) ?? "")
            out.raw = field
            return out
        }
    }

    var passwordHistory: [(password: String, date: String)] {
        raw["passwordHistory"].array.compactMap { entry in
            entry["password"].text.flatMap(key.open).map { ($0, entry["lastUsedDate"].text ?? "") }
        }
    }

    var passwordChanged: String? { raw["login"]["passwordRevisionDate"].text }

    var attachments: [Attachment] {
        raw["attachments"].array.compactMap { a in
            guard let id = a["id"].text,
                  let encName = a["fileName"].text,
                  let fileName = key.open(encName),
                  let url = a["url"].text,
                  let sizeText = a["size"].text ?? a["size"].int.map(String.init),
                  let size = Int64(sizeText) else { return nil }
            let attachKey: SymmetricKeyPair
            if let encKey = a["key"].text {
                guard let keyData = try? EncString(encKey).decrypt(with: key),
                      let pair = try? SymmetricKeyPair(keyData) else { return nil }
                attachKey = pair
            } else {
                attachKey = key
            }
            return Attachment(id: id, fileName: fileName, size: size, url: url, key: attachKey)
        }
    }
}

extension ItemKind {
    /// Where the kind's own fields are in a cipher.
    var part: String {
        switch self {
        case .login: "login"
        case .note: "secureNote"
        case .card: "card"
        case .identity: "identity"
        case .sshKey: "sshKey"
        }
    }
}

extension Item {
    init?(raw: JSON, ring: KeyRing) {
        guard let id = raw["id"].text, let kind = raw["type"].int.flatMap(ItemKind.init), let key = try? ring.key(for: raw) else { return nil }
        let record = BitwardenRecord(kind: kind, raw: raw, key: key)
        self.init(
            id: id, kind: kind, name: raw["name"].text.flatMap(key.open) ?? "", subtitle: Item.subtitle(kind, record.value),
            sites: raw["login"]["uris"].array.compactMap { site in site["uri"].text.flatMap(key.open).map { SavedSite($0, match: site["match"].int) } },
            organizationID: raw["organizationId"].text, folderID: raw["folderId"].text,
            collectionIDs: raw["collectionIds"].array.compactMap(\.text), isFavorite: raw["favorite"].flag,
            isTrashed: raw["deletedDate"].text != nil, needsReprompt: raw["reprompt"].int == 1,
            canEdit: raw["edit"] != .bool(false), canViewPassword: raw["viewPassword"] != .bool(false),
            hasTOTP: raw["login"]["totp"].text != nil && record.value("totp") != "", hasPasskey: !raw["login"]["fido2Credentials"].array.isEmpty,
            changed: raw["revisionDate"].text ?? "", record: record)
    }

    fileprivate func cipher() throws -> BitwardenRecord {
        guard let record = record as? BitwardenRecord else { throw VaultError.notFound }
        return record
    }
}

extension ItemDraft {
    /// Only what changed is sealed again; everything else goes back as the very
    /// ciphertext the server holds.
    /// `ownKey`: a new item gets a key of its own, sealed with its owner's.
    func body(ring: KeyRing, ownKey: Bool = false, now: Date = .now) throws -> JSON {
        let name = try checkedName()
        let stored = try original?.cipher()
        let raw = stored?.raw
        let own = ownKey && original == nil ? try SymmetricKeyPair.generate() : nil
        let key = try stored?.key ?? own ?? ring.base(organizationID: organizationID)
        let date = now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true))
        func seal(_ value: String) throws -> JSON { value.isEmpty ? .null : .string(try key.seal(value)) }

        var body = raw ?? ["type": .int(Int64(kind.rawValue)), "organizationId": JSON(organizationID), "key": nil]
        if let own { body["key"] = .string(try EncString.encrypt(own.rawData(), with: ring.base(organizationID: organizationID)).description) }
        if original == nil || original?.name != name { body["name"] = try seal(name) }
        if original == nil || (original?.notes ?? "") != notes { body["notes"] = try seal(notes) }
        body["favorite"] = .bool(favorite)
        body["reprompt"] = reprompt ? 1 : 0
        body["folderId"] = JSON(folderID)

        var part = body[kind.part]
        if !part.isObject { part = [:] }
        if kind == .note, part["type"].isNull { part["type"] = 0 }
        for field in kind.fieldNames {
            let value = values[field] ?? ""
            if original != nil, (original?.value(field) ?? "") == value { continue }
            if kind == .login, field == "password", let old = part["password"].text {
                body["passwordHistory"] = .array(Array(([["password": .string(old), "lastUsedDate": .string(date)]]
                    + body["passwordHistory"].array).prefix(joined == nil ? 5 : .max)))
                part["passwordRevisionDate"] = .string(date)
            }
            part[field] = try seal(value)
        }
        if kind == .login {
            var kept = part["uris"].array.map { (text: $0["uri"].text.flatMap(key.open), raw: $0) }
            part["uris"] = .array(try sites.map { SavedSite($0.text.trimmingCharacters(in: .whitespacesAndNewlines), match: $0.match) }.filter { !$0.text.isEmpty }.map { site in
                let uri = site.text, match = JSON(site.match)
                if let at = kept.firstIndex(where: { $0.text == uri }) {
                    var raw = kept.remove(at: at).raw
                    if raw["match"].int != site.match { raw["match"] = match }
                    return raw
                }
                let checksum = Data(SHA256.hash(data: Data(uri.utf8))).base64EncodedString()
                return ["uri": try seal(uri), "uriChecksum": try seal(checksum), "match": match]
            })
        }
        if original == nil, kind == .login {
            part["fido2Credentials"] = .array(try passkeys.map { try $0.record(encrypt: key.seal) })
            if !passwordHistory.isEmpty {
                body["passwordHistory"] = .array(try passwordHistory.map { ["password": try seal($0.password), "lastUsedDate": .string($0.date)] })
            }
        }
        if !removedPasskeys.isEmpty {
            part["fido2Credentials"] = .array(part["fido2Credentials"].array.filter { record in
                Passkey(record: record, decrypt: key.open).map { !removedPasskeys.contains($0.credentialID) } ?? true
            })
        }
        if forgetsHistory { body["passwordHistory"] = [] }
        if let joined, kind == .login {
            if !joined.passkeys.isEmpty { part["fido2Credentials"] = .array(part["fido2Credentials"].array + (try joined.passkeys.map { try Passkey.rewritten($0, key.seal) })) }
            if !joined.history.isEmpty {
                let old = try joined.history.map { JSON.object(["password": try seal($0.password), "lastUsedDate": .string($0.date.isEmpty ? date : $0.date)]) }
                body["passwordHistory"] = .array(MergedIn.ordered(body["passwordHistory"].array + old, by: "lastUsedDate"))
            }
        }
        body[kind.part] = part

        let before = original?.fields ?? []
        body["fields"] = .array(try fields.map { field in
            if let raw = field.raw, before.contains(field) { return raw }
            var out = field.raw ?? ["linkedId": nil]
            out["type"] = .int(Int64(field.kind.rawValue))
            out["name"] = try seal(field.name)
            out["value"] = try seal(field.value)
            return out
        })
        if let revision = raw?["revisionDate"].text { body["lastKnownRevisionDate"] = .string(revision) }
        return body
    }
}

extension Item {
    /// A file under a key of its own, and what the server is told about it first.
    func sealedAttachment(name: String, _ plain: Data) throws -> (body: JSON, name: String, blob: Data) {
        let key = try cipher().key, own = try SymmetricKeyPair.generate()
        guard case .symmetric(let iv, let ct, let mac) = try EncString.encrypt(plain, with: own) else { throw AttachmentError.badFormat }
        let blob = Data([2]) + iv + mac + ct, sealedName = try key.seal(name)
        return (["key": .string(try EncString.encrypt(own.rawData(), with: key).description), "fileName": .string(sealedName),
                 "fileSize": .int(Int64(blob.count)), "adminRequest": false], sealedName, blob)
    }

    /// The item with a passkey put in: one for the same site and user is replaced.
    func body(adding passkey: Passkey) throws -> JSON {
        guard kind == .login else { throw VaultError.passkeyNeedsLogin }
        let cipher = try cipher()
        let (raw, key) = (cipher.raw, cipher.key)
        var body = raw
        var login = raw["login"]
        let kept = login["fido2Credentials"].array.filter { record in
            guard let old = Passkey(record: record, decrypt: key.open) else { return true }
            return old.credentialID != passkey.credentialID && !(old.rpID == passkey.rpID && old.userHandle == passkey.userHandle)
        }
        login["fido2Credentials"] = .array(kept + [try passkey.record(encrypt: key.seal)])
        if login["username"].text == nil, let name = passkey.userName, !name.isEmpty { login["username"] = .string(try key.seal(name)) }
        body["login"] = login
        if let revision = raw["revisionDate"].text { body["lastKnownRevisionDate"] = .string(revision) }
        return body
    }

    func body(removing credentialID: String) throws -> JSON {
        let cipher = try cipher()
        var body = cipher.raw, login = body["login"]
        login["fido2Credentials"] = .array(login["fido2Credentials"].array.filter {
            Passkey(record: $0, decrypt: cipher.key.open)?.credentialID != credentialID
        })
        body["login"] = login
        if let revision = body["revisionDate"].text { body["lastKnownRevisionDate"] = .string(revision) }
        return body
    }
}
