import Foundation

public struct KdbxEntry: Sendable, Hashable, Identifiable {
    public let id: String
    public let title: String?
    public let username: String?
    public let url: String?
    /// Groups from the top one down, joined with "/", the root group omitted: `Работа/Серверы`.
    public let group: String
    public let inRecycleBin: Bool
}

/// An opened, read-only KeePass database. Errors are `KdbxError`.
public final class KdbxFile: Sendable {
    public let entries: [KdbxEntry]
    private let vault: KdbxVault

    private init(vault: KdbxVault) {
        self.vault = vault
        entries = vault.entries().map {
            KdbxEntry(id: $0.id, title: $0.title, username: $0.username, url: $0.url,
                      group: $0.groupPath.dropFirst().joined(separator: "/"), inRecycleBin: $0.inRecycleBin)
        }
    }

    /// `maxMemory` caps the Argon2 memory the file may demand; over it throws `KdbxError.KdfTooExpensive`.
    public static func open(data: Data, password: Data? = nil, keyFile: Data? = nil, maxMemory: UInt64? = nil) throws -> KdbxFile {
        KdbxFile(vault: try KeywardKdbx.open(bytes: data, password: password, keyFile: keyFile, maxMemoryBytes: maxMemory))
    }

    public func password(for id: String) throws -> Data? {
        try vault.password(id: id)
    }
}
