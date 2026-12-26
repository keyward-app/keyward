import Foundation

public struct KdbxEntry: Sendable, Hashable, Identifiable {
    public let id: String
    public let title: String?
    public let username: String?
    public let url: String?
    /// Groups from the top one down, joined with "/", the root group omitted: `Работа/Серверы`.
    public let group: String
    public let inRecycleBin: Bool
    public let hasPassword: Bool
    /// A TOTP is stored; `totpURI(for:)` throws `KdbxError.TotpUnreadable` when it cannot be read.
    public let hasTOTP: Bool
    /// A KeePassXC passkey is stored. Its private key is never exposed.
    public let hasPasskey: Bool
    public let tags: [String]
    /// Only when the file says the entry expires.
    public let expires: Date?
    public let modified: Date?
    /// Sorted by name.
    public let attachments: [KdbxAttachment]
}

public struct KdbxAttachment: Sendable, Hashable {
    public let name: String
    public let size: UInt64
}

/// A custom field without its value; read the value with `KdbxFile.fieldValue(for:name:)`.
public struct KdbxField: Sendable, Hashable {
    public let name: String
    public let protected: Bool
}

/// An opened, read-only KeePass database. Errors are `KdbxError`.
public final class KdbxFile: Sendable {
    public let entries: [KdbxEntry]
    private let vault: KdbxVault

    private init(vault: KdbxVault) {
        self.vault = vault
        entries = vault.entries().map {
            KdbxEntry(id: $0.id, title: $0.title, username: $0.username, url: $0.url,
                      group: $0.groupPath.dropFirst().joined(separator: "/"), inRecycleBin: $0.inRecycleBin,
                      hasPassword: $0.hasPassword, hasTOTP: $0.hasTotp, hasPasskey: $0.hasPasskey, tags: $0.tags,
                      expires: $0.expires.map { Date(timeIntervalSince1970: TimeInterval($0)) },
                      modified: $0.modified.map { Date(timeIntervalSince1970: TimeInterval($0)) },
                      attachments: $0.attachments.map { KdbxAttachment(name: $0.name, size: $0.size) })
        }
    }

    /// `maxMemory` caps the Argon2 memory the file may demand; over it throws `KdbxError.KdfTooExpensive`.
    public static func open(data: Data, password: Data? = nil, keyFile: Data? = nil, maxMemory: UInt64? = nil) throws -> KdbxFile {
        KdbxFile(vault: try KeywardKdbx.open(bytes: data, password: password, keyFile: keyFile, maxMemoryBytes: maxMemory))
    }

    /// Secrets are fetched by entry id and come back as bytes. An unknown id gives `nil` (or `[]`).
    /// `{REF:..@I:<uuid>}` in the password and notes is expanded when the target exists, otherwise left as written.
    public func password(for id: String) throws -> Data? {
        try vault.password(id: id)
    }

    public func notes(for id: String) throws -> Data? {
        try vault.notes(id: id)
    }

    /// Custom fields sorted by name (file order is lost in the library). Standard, TOTP and passkey fields are not included.
    public func fields(for id: String) throws -> [KdbxField] {
        try vault.fields(id: id).map { KdbxField(name: $0.name, protected: $0.protected) }
    }

    public func fieldValue(for id: String, name: String) throws -> Data? {
        try vault.fieldValue(id: id, name: name)
    }

    /// Throws `KdbxError.AttachmentTooLarge` when the attachment is over `maxBytes`.
    public func attachment(for id: String, name: String, maxBytes: UInt64) throws -> Data? {
        try vault.attachment(id: id, name: name, maxBytes: maxBytes)
    }

    /// An `otpauth://` or `steam://` address that `KeywardKit.TOTP(_:)` reads. A secret: ask only when needed.
    /// Throws `KdbxError.TotpUnreadable` for an entry whose TOTP cannot be read.
    public func totpURI(for id: String) throws -> String? {
        try vault.totpUri(id: id).map { String(decoding: $0, as: UTF8.self) }
    }
}
