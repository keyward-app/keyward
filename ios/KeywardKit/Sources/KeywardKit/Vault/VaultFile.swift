import Foundation

/// A vault in a file, in Bitwarden's formats: every client of either server reads them.
public enum VaultFile {
    public enum Problem: Error, Equatable {
        case needsPassword
        case wrongPassword
        /// Sealed with the key of the account it came from.
        case lockedToAccount
        case unknown
    }

    public struct Entry: Sendable {
        public var draft: ItemDraft
        public var folder: String?
    }

    // MARK: Writing

    /// What is the person's own: items of organizations and the trash stay out, as in Bitwarden.
    public static func items(_ snapshot: Snapshot) -> [Item] {
        snapshot.items.filter { $0.organizationID == nil && !$0.isTrashed }
    }

    public static func write(_ snapshot: Snapshot, password: String?) throws -> Data {
        let items = items(snapshot)
        let used = Set(items.compactMap(\.folderID))
        let file: JSON = [
            "encrypted": false,
            "folders": .array(snapshot.folders.filter { used.contains($0.id) }.map { ["id": .string($0.id), "name": .string($0.name)] }),
            "items": .array(try items.map(plain)),
        ]
        guard let password else { return try file.data() }
        let salt = try Random.bytes(16).base64EncodedString()
        let key = try MasterKey.derive(password: password, salt: Data(salt.utf8), kdf: .argon2id(iterations: 3, memoryMiB: 64, parallelism: 4)).stretch()
        return try JSON.object([
            "encrypted": true, "passwordProtected": true, "salt": .string(salt),
            "kdfType": 1, "kdfIterations": 3, "kdfMemory": 64, "kdfParallelism": 4,
            "encKeyValidation_DO_NOT_EDIT": .string(try key.seal(UUID().uuidString)),
            "data": .string(try EncString.encrypt(file.data(), with: key).description),
        ]).data()
    }

    /// Bitwarden's table, column for column as in `crates/vault/src/export.rs`. It has no place for SSH keys, passkeys,
    /// old passwords and what is on a card or in an identity.
    public static func writeTable(_ snapshot: Snapshot) -> Data {
        let folders = Dictionary(snapshot.folders.map { ($0.id, $0.name) }) { a, _ in a }
        let lines = items(snapshot).filter { $0.kind != .sshKey }.map { item in
            [item.folderID.flatMap { folders[$0] } ?? "", item.isFavorite ? "1" : "", "\(item.kind)", item.name, item.notes ?? "",
             item.fields.map { "\($0.name): \($0.value)" }.joined(separator: "\n"), item.needsReprompt ? "1" : "0",
             item.kind == .login ? item.sites.map(\.text).joined(separator: ",") : ""]
                + ["username", "password", "totp"].map { item.kind == .login ? item.value($0) ?? "" : "" }
        }
        let head = "folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password,login_totp\n"
        return Data((head + lines.map { $0.map(cell).joined(separator: ",") + "\n" }.joined()).utf8)
    }

    /// Quoted where the reader would split it, and where the old client does. The quotes do not stop a spreadsheet from
    /// taking a value for a formula, and another value would no longer be the password: the screen warns instead.
    private static func cell(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { $0 == "," || $0 == "\"" || Character($0).isNewline }) || text.unicodeScalars.first.map("=+-@\t".unicodeScalars.contains) == true else { return text }
        return "\"" + text.replacing("\"", with: "\"\"") + "\""
    }

    private static func plain(_ item: Item) throws -> JSON {
        var part: JSON = item.kind == .note ? ["type": 0] : [:]
        for field in item.kind.fieldNames { part[field] = JSON(item.value(field)) }
        if item.kind == .login {
            part["uris"] = .array(item.sites.map { ["uri": .string($0.text), "match": JSON($0.match)] })
            part["fido2Credentials"] = .array(try item.record.passkeys.map { try $0.record { $0 } })
        }
        let history = item.record.passwordHistory.map { JSON.object(["password": .string($0.password), "lastUsedDate": .string($0.date)]) }
        return [
            "id": .string(item.id), "organizationId": nil, "collectionIds": nil, "folderId": JSON(item.folderID),
            "type": .int(Int64(item.kind.rawValue)), "name": .string(item.name), "notes": JSON(item.notes),
            "favorite": .bool(item.isFavorite), "reprompt": item.needsReprompt ? 1 : 0,
            "fields": .array(item.fields.map {
                ["name": .string($0.name), "value": .string($0.value), "type": .int(Int64($0.kind.rawValue)), "linkedId": $0.raw?["linkedId"] ?? nil]
            }),
            "passwordHistory": history.isEmpty ? nil : .array(history),
            item.kind.part: part,
        ]
    }

    // MARK: Reading

    public static func read(_ data: Data, password: String? = nil) throws -> [Entry] {
        guard let file = try? JSON.parse(data), file.isObject else { return try table(data) }
        guard file["encrypted"].flag else {
            guard case .array(let items) = file["items"] else { throw Problem.unknown }
            let folders = Dictionary(file["folders"].array.compactMap { f in f["id"].text.flatMap { id in f["name"].text.map { (id, $0) } } }) { a, _ in a }
            return items.compactMap { item in entry(item).map { Entry(draft: $0, folder: item["folderId"].text.flatMap { folders[$0] }) } }
        }
        guard file["passwordProtected"].flag else { throw Problem.lockedToAccount }
        guard let password else { throw Problem.needsPassword }
        func number(_ name: String) throws -> UInt32 {
            guard let n = file[name].int.flatMap(UInt32.init(exactly:)) else { throw Problem.unknown }
            return n
        }
        guard let salt = file["salt"].text, let sealed = file["data"].text else { throw Problem.unknown }
        let kdf: Kdf = file["kdfType"].int == 1
            ? .argon2id(iterations: try number("kdfIterations"), memoryMiB: try number("kdfMemory"), parallelism: try number("kdfParallelism"))
            : .pbkdf2(iterations: try number("kdfIterations"))
        let key = try MasterKey.derive(password: password, salt: Data(salt.utf8), kdf: kdf).stretch()
        let inside: Data
        do { inside = try EncString(sealed).decrypt(with: key) } catch CryptoError.macMismatch { throw Problem.wrongPassword }
        guard let open = try? JSON.parse(inside), !open["encrypted"].flag else { throw Problem.unknown }
        return try read(inside)
    }

    private static func entry(_ item: JSON) -> ItemDraft? {
        guard let kind = item["type"].int.flatMap(ItemKind.init), item["deletedDate"].text == nil else { return nil }
        let part = item[kind.part]
        var draft = ItemDraft(new: kind)
        draft.name = named(item["name"].text)
        draft.notes = item["notes"].text ?? ""
        draft.favorite = item["favorite"].flag
        draft.reprompt = item["reprompt"].int == 1
        for field in kind.fieldNames { draft.values[field] = part[field].text }
        draft.sites = part["uris"].array.compactMap { site in site["uri"].text.map { SavedSite($0, match: site["match"].int) } }
        draft.fields = item["fields"].array.map { field in
            var out = CustomField(kind: field["type"].int.flatMap(CustomField.Kind.init) ?? .text, name: field["name"].text ?? "", value: field["value"].text ?? "")
            if !field["linkedId"].isNull { out.raw = ["linkedId": field["linkedId"]] }
            return out
        }
        draft.passkeys = part["fido2Credentials"].array.compactMap { Passkey(record: $0) { $0 } }
        draft.passwordHistory = item["passwordHistory"].array.compactMap { old in old["password"].text.map { ($0, old["lastUsedDate"].text ?? "1970-01-01T00:00:00.000Z") } }
        return draft
    }

    private static func named(_ name: String?) -> String {
        name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? name! : "-"
    }

    // MARK: CSV

    /// The names of one column in Bitwarden, Chrome, Firefox, Apple's Passwords, 1Password and LastPass.
    private static let columns: [String: Set<String>] = [
        "name": ["name", "title"], "uri": ["login_uri", "url", "website", "urls"],
        "username": ["login_username", "username"], "password": ["login_password", "password"],
        "totp": ["login_totp", "otpauth", "totp", "one-time password"], "notes": ["notes", "note", "extra"],
        "folder": ["folder", "grouping"], "favorite": ["favorite", "fav"], "type": ["type"],
        "fields": ["fields"], "reprompt": ["reprompt"],
    ]

    private static func table(_ data: Data) throws -> [Entry] {
        guard var text = String(data: data, encoding: .utf8) else { throw Problem.unknown }
        if text.hasPrefix("\u{feff}") { text.removeFirst() }
        var lines = rows(text)
        guard !lines.isEmpty else { throw Problem.unknown }
        let head = lines.removeFirst().map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        let at = columns.mapValues { names in head.firstIndex(where: names.contains) }
        guard at["password"] ?? nil != nil, at["username"] ?? nil != nil || at["name"] ?? nil != nil else { throw Problem.unknown }
        return lines.compactMap { line in
            func cell(_ name: String) -> String { (at[name] ?? nil).flatMap { $0 < line.count ? line[$0] : nil } ?? "" }
            guard line.contains(where: { !$0.isEmpty }) else { return nil }
            // Of another program: a card with a password in it is a login here, or the password would be lost.
            let signsIn = ["uri", "username", "password", "totp"].contains { !cell($0).isEmpty }
            let isNote = cell("type") == "note" && !signsIn || cell("uri") == "http://sn"
            var draft = ItemDraft(new: isNote ? .note : signsIn ? .login : cell("type") == "card" ? .card : cell("type") == "identity" ? .identity : .login)
            // Bitwarden keeps several addresses in one cell; 1Password too.
            if !isNote {
                draft.sites = cell("uri").split(whereSeparator: { $0 == "," || $0.isNewline }).map { SavedSite($0.trimmingCharacters(in: .whitespaces)) }
                draft.values = ["username": cell("username"), "password": cell("password"), "totp": cell("totp")]
            }
            draft.name = named(cell("name").isEmpty ? draft.sites.first.map { URL(string: $0.text)?.host() ?? $0.text } : cell("name"))
            draft.notes = cell("notes")
            draft.favorite = cell("favorite") == "1"
            draft.reprompt = cell("reprompt") == "1"
            for line in cell("fields").split(separator: "\n", omittingEmptySubsequences: false) {
                if let colon = line.firstRange(of: ": ") {
                    draft.fields.append(CustomField(kind: .text, name: String(line[..<colon.lowerBound]), value: String(line[colon.upperBound...])))
                } else if let last = draft.fields.indices.last { draft.fields[last].value += "\n" + line }
            }
            return Entry(draft: draft, folder: cell("folder").isEmpty ? nil : cell("folder"))
        }
    }

    private static func rows(_ text: String) -> [[String]] {
        var out: [[String]] = [], row: [String] = [], cell = "", quoted = false
        // By scalars: a quote and an accent after it would be one character.
        var rest = text.unicodeScalars.makeIterator(), next = rest.next()
        while let c = next {
            next = rest.next()
            switch c {
            case "\"" where quoted && next == "\"": cell.unicodeScalars.append("\""); next = rest.next()
            case "\"": quoted.toggle()
            case "," where !quoted: row.append(cell); cell = ""
            case _ where !quoted && c.properties.isWhitespace && Character(c).isNewline: out.append(row + [cell]); row = []; cell = ""
            default: cell.unicodeScalars.append(c)
            }
        }
        if !row.isEmpty || !cell.isEmpty { out.append(row + [cell]) }
        return out
    }

    // MARK: Twice

    /// Without what the vault already has: the same file read again adds nothing.
    public static func new(_ entries: [Entry], in snapshot: Snapshot) -> [Entry] {
        func same(_ kind: ItemKind, _ name: String, _ notes: String?, _ uris: [String], _ value: (String) -> String?) -> [String] {
            [String(kind.rawValue), name, notes ?? ""] + kind.fieldNames.map { value($0) ?? "" } + uris
        }
        var seen = Set(items(snapshot).map { item in same(item.kind, item.name, item.notes, item.uris, item.value) })
        // A table carries only the name and the notes of these.
        for item in items(snapshot) where [.card, .identity].contains(item.kind) { seen.insert(same(item.kind, item.name, item.notes, []) { _ in nil }) }
        return entries.filter { seen.insert(same($0.draft.kind, $0.draft.name, $0.draft.notes, $0.draft.sites.map(\.text), $0.draft.values.lookup)).inserted }
    }
}

private extension [String: String] {
    func lookup(_ key: String) -> String? { self[key] }
}
