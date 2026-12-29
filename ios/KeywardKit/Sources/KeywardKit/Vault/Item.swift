import Foundation

public enum ItemKind: Int, CaseIterable, Codable, Sendable {
    case login = 1, note, card, identity, sshKey

    /// The kind's own fields, in the order a person reads them.
    public var fieldNames: [String] {
        switch self {
        case .login: ["username", "password", "totp"]
        case .note: []
        case .card: ["cardholderName", "number", "expMonth", "expYear", "code", "brand"]
        case .identity: ["title", "firstName", "middleName", "lastName", "email", "phone", "username", "company",
                         "address1", "address2", "address3", "city", "state", "postalCode", "country",
                         "ssn", "passportNumber", "licenseNumber"]
        case .sshKey: ["publicKey", "keyFingerprint", "privateKey"]
        }
    }

    public static let secretFields: Set<String> = ["password", "totp", "number", "code", "ssn", "passportNumber", "licenseNumber", "privateKey"]
}

public struct CustomField: Equatable, Sendable {
    public enum Kind: Int, Sendable { case text, hidden, boolean, linked }
    public var kind: Kind
    public var name: String
    public var value: String
    /// The field as the server holds it: what this app cannot say goes back unchanged.
    var raw: JSON?

    public init(kind: Kind, name: String, value: String) {
        self.kind = kind
        self.name = name
        self.value = value
    }
}

/// An item's contents behind its server's own encryption, opened only when asked for.
protocol ItemRecord: Sendable {
    func value(_ field: String) -> String?
    var notes: String? { get }
    var fields: [CustomField] { get }
    var passkeys: [Passkey] { get }
    var passwordHistory: [(password: String, date: String)] { get }
    var attachments: [Attachment] { get }
    /// ISO 8601.
    var passwordChanged: String? { get }
    /// Nil when something in it does not open.
    func mergeSource() -> MergeSource?
}

/// An item: what lists and search need is open, secrets are opened when asked for.
public struct Item: Identifiable, Sendable {
    public let id: String
    public let kind: ItemKind
    public private(set) var name: String
    public let subtitle: String
    public let sites: [SavedSite]
    public private(set) var organizationID: String?
    public private(set) var folderID: String?
    public private(set) var collectionIDs: [String]
    public let isFavorite: Bool
    public private(set) var isTrashed: Bool
    public let needsReprompt: Bool
    public let canEdit: Bool
    public let canViewPassword: Bool
    public let hasTOTP: Bool
    public let hasPasskey: Bool
    /// When the server last saw it change, ISO 8601.
    public let changed: String
    let record: any ItemRecord

    /// How the item will look once the server has moved it.
    public func placed(in folder: String?) -> Item {
        var moved = self
        moved.folderID = folder
        return moved
    }

    /// Among the personal ones when `collection` is nil.
    public func moved(to collection: Snapshot.Named?) -> Item {
        var moved = placed(in: nil)
        moved.organizationID = collection?.organizationID
        moved.collectionIDs = [collection?.id].compactMap { $0 }
        return moved
    }

    public func named(_ name: String) -> Item {
        var renamed = self
        renamed.name = name
        return renamed
    }

    public func thrownAway() -> Item {
        var thrown = self
        thrown.isTrashed = true
        return thrown
    }

    public func takenBack() -> Item {
        var kept = self
        kept.isTrashed = false
        return kept
    }

    public func value(_ field: String) -> String? { record.value(field) }
    public var uris: [String] { sites.map(\.text) }
    public var notes: String? { record.notes }
    public var fields: [CustomField] { record.fields }
    public var passkeys: [Passkey] { record.passkeys }
    public var passwordHistory: [(password: String, date: String)] { record.passwordHistory }
    public var attachments: [Attachment] { record.attachments }
    public var totp: TOTP? { value("totp").flatMap(TOTP.init) }

    static func subtitle(_ kind: ItemKind, _ value: (String) -> String?) -> String {
        switch kind {
        case .login: value("username") ?? ""
        case .note: ""
        case .card: value("brand") ?? ""
        case .identity: [value("firstName"), value("lastName")].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        case .sshKey: value("keyFingerprint") ?? ""
        }
    }

    public func matches(_ query: String) -> Bool {
        query.split(separator: " ").allSatisfy { word in
            ([name, subtitle] + uris).contains { $0.localizedStandardContains(word) }
        }
    }
}

/// An edit. What the app does not know about the original goes back unchanged.
public struct ItemDraft: Sendable {
    public let kind: ItemKind
    public var name: String
    public var notes: String
    public var values: [String: String]
    public var sites: [SavedSite]
    public var fields: [CustomField]
    public var favorite: Bool
    public var reprompt: Bool
    public var folderID: String?
    public let organizationID: String?
    public var collectionIDs: [String]
    public let original: Item?
    /// Credential IDs of the original's passkeys that go away with this edit.
    public var removedPasskeys: Set<String> = []
    public var forgetsHistory = false
    /// Of a new item only, as an import brings them.
    public var passkeys: [Passkey] = []
    public var passwordHistory: [(password: String, date: String)] = []
    /// Of a stored login only.
    var joined: MergedIn?

    public init(new kind: ItemKind, organizationID: String? = nil, collectionIDs: [String] = []) {
        self.kind = kind
        name = ""
        notes = ""
        values = [:]
        sites = []
        fields = []
        favorite = false
        reprompt = false
        self.organizationID = organizationID
        self.collectionIDs = collectionIDs
        original = nil
    }

    public init(editing item: Item) {
        kind = item.kind
        name = item.name
        notes = item.notes ?? ""
        values = Dictionary(uniqueKeysWithValues: item.kind.fieldNames.map { ($0, item.value($0) ?? "") })
        sites = item.sites
        fields = item.fields
        favorite = item.isFavorite
        reprompt = item.needsReprompt
        folderID = item.folderID
        organizationID = item.organizationID
        collectionIDs = item.collectionIDs
        original = item
    }

    func checkedName() throws -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw VaultError.nameEmpty }
        return name
    }
}

extension ItemDraft {
    /// The same edit on the item as it is now. What only one side changed is kept;
    /// a value both sides changed differently is a conflict for a person to solve.
    func rebased(in contents: any VaultContents) throws -> ItemDraft {
        guard let original else { return self }
        guard let now = contents.snapshot.items.first(where: { $0.id == original.id }) else { throw APIError.conflict }
        return now.changed == original.changed ? self : try rebased(on: now, from: original)
    }

    private func rebased(on now: Item, from original: Item) throws -> ItemDraft {
        let before = ItemDraft(editing: original)
        var out = ItemDraft(editing: now)
        func merge<T: Equatable>(_ path: WritableKeyPath<ItemDraft, T>) throws {
            let mine = self[keyPath: path], theirs = out[keyPath: path], old = before[keyPath: path]
            if mine == old || mine == theirs { return }
            guard theirs == old else { throw APIError.conflict }
            out[keyPath: path] = mine
        }
        try merge(\.name)
        try merge(\.notes)
        for field in kind.fieldNames { try merge(\.values[field]) }
        try merge(\.sites)
        try merge(\.fields)
        try merge(\.favorite)
        try merge(\.reprompt)
        try merge(\.folderID)
        try merge(\.collectionIDs)
        out.removedPasskeys = removedPasskeys
        out.forgetsHistory = forgetsHistory
        return out
    }
}
