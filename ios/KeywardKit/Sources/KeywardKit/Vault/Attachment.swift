import Foundation

/// One file attached to a cipher, metadata decrypted at parse time.
public struct Attachment: Sendable, Identifiable {
    public let id: String
    public let fileName: String
    public let size: Int64
    public let url: String
    /// Resolved key: attachment's own key (if present) or the cipher's key.
    let key: SymmetricKeyPair
}

/// Attachment download + decrypt errors.
public enum AttachmentError: Error, Equatable {
    case notBitwarden
    case tooLarge(Int64)
    case badFormat
    case badUrl
}

/// Maximum attachment size accepted for download+decrypt in memory.
/// Bitwarden allows up to 500 MB, but on mobile decrypting that in-process
/// would trigger jettison. 100 MB covers all realistic password-manager attachments.
public let attachmentSizeLimit: Int64 = 100 * 1024 * 1024
