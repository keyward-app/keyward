import Foundation

public enum KdbxLimits {
    /// A file over this is refused before it is read.
    public static let maxFile = 64 * 1024 * 1024
    public static let maxAttachment: UInt64 = 25 * 1024 * 1024
    /// The most Argon2 memory a file may ask for on a phone.
    public static let maxKdfMemory: UInt64 = 512 * 1024 * 1024

    public static func fits(_ size: Int) -> Bool { size <= maxFile }
}

/// What went wrong, without the words: the app says it in the language of the screen.
public enum KdbxProblem: Error, Equatable, Sendable {
    case tooBig, wrongCredentials, badKeyFile, notKeePass, unsupportedVersion, damaged, tooMuchMemory
    case attachmentTooLarge, totpUnreadable, unreadable

    public init(_ error: Error) {
        if let problem = error as? KdbxProblem { self = problem; return }
        switch error as? KdbxError {
        case .WrongCredentials: self = .wrongCredentials
        case .KeyFile: self = .badKeyFile
        case .NotAKeePassFile: self = .notKeePass
        case .UnsupportedVersion: self = .unsupportedVersion
        case .Damaged: self = .damaged
        case .KdfTooExpensive: self = .tooMuchMemory
        case .AttachmentTooLarge: self = .attachmentTooLarge
        case .TotpUnreadable: self = .totpUnreadable
        case nil: self = .unreadable
        }
    }
}

public struct KdbxSection: Equatable, Sendable {
    /// The group path; empty for entries outside any group.
    public let title: String
    public let entries: [KdbxEntry]
}

public struct KdbxListing: Equatable, Sendable {
    public let sections: [KdbxSection]
    public let trash: [KdbxEntry]
}

public enum KdbxBrowse {
    /// Throws `KdbxProblem`.
    public static func open(data: Data, password: String, keyFile: Data?) throws -> KdbxFile {
        guard KdbxLimits.fits(data.count) else { throw KdbxProblem.tooBig }
        do {
            return try KdbxFile.open(data: data, password: Self.password(password, hasKeyFile: keyFile != nil),
                                     keyFile: keyFile, maxMemory: KdbxLimits.maxKdfMemory)
        } catch { throw KdbxProblem(error) }
    }

    /// With a key file, an empty password means there is none.
    public static func password(_ typed: String, hasKeyFile: Bool) -> Data? {
        typed.isEmpty && hasKeyFile ? nil : Data(typed.utf8)
    }

    /// Every word of the query must be in the title, user name, address, group or a tag.
    public static func listing(_ entries: [KdbxEntry], query: String) -> KdbxListing {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let found = entries.filter { entry in
            let text = ([entry.title, entry.username, entry.url, entry.group] + entry.tags).compactMap { $0 }
            return words.allSatisfy { word in text.contains { $0.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) != nil } }
        }
        let byGroup = Dictionary(grouping: found.filter { !$0.inRecycleBin }, by: \.group)
        return KdbxListing(
            sections: byGroup.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                .map { KdbxSection(title: $0, entries: sorted(byGroup[$0] ?? [])) },
            trash: sorted(found.filter(\.inRecycleBin)))
    }

    private static func sorted(_ entries: [KdbxEntry]) -> [KdbxEntry] {
        entries.sorted { ($0.title ?? "").localizedStandardCompare($1.title ?? "") == .orderedAscending }
    }
}
