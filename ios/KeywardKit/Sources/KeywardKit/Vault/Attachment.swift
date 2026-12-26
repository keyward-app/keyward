import CryptoKit
import Foundation

/// One file attached to a cipher, metadata decrypted at parse time.
public struct Attachment: Sendable, Identifiable {
    public let id: String
    public let fileName: String
    public let size: Int64
    public let url: String
    /// Resolved key: attachment's own key (if present) or the cipher's key. Bitwarden only.
    let key: SymmetricKeyPair?
    /// Per-attachment AES-256-GCM key. Keyward only.
    let attachmentKey: SymmetricKey?

    /// Bitwarden attachment.
    init(id: String, fileName: String, size: Int64, url: String, key: SymmetricKeyPair) {
        self.id = id; self.fileName = fileName; self.size = size; self.url = url
        self.key = key; self.attachmentKey = nil
    }

    /// Keyward attachment.
    init(id: String, fileName: String, size: Int64, attachmentKey: SymmetricKey) {
        self.id = id; self.fileName = fileName; self.size = size; self.url = ""
        self.key = nil; self.attachmentKey = attachmentKey
    }
}

/// Attachment download + decrypt errors.
public enum AttachmentError: Error, Equatable {
    case notBitwarden
    case tooLarge(Int64)
    case badFormat
    case badUrl
    /// The file is larger than the upload limit (25 MiB with envelope).
    case tooLargeToUpload
    /// The organisation's attachment quota is full.
    case quotaFull
    /// The attachment ID is already taken on this item.
    case idTaken
    /// No access: item not found or vault is read-only.
    case noAccess
}

/// Maximum attachment size accepted for download+decrypt in memory.
/// Bitwarden allows up to 500 MB, but on mobile decrypting that in-process
/// would trigger jettison. 100 MB covers all realistic password-manager attachments.
public let attachmentSizeLimit: Int64 = 100 * 1024 * 1024

/// Maximum plain-file size for a Keyward attachment upload (server limit: 25 MiB including envelope).
public let keywardAttachmentSizeLimit: Int = 25 * 1024 * 1024 - 128
