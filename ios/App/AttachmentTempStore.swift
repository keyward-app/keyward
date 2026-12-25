import Foundation

/// Writes decrypted attachment data to a short-lived private temp directory.
/// The file is protected with completeFileProtection and excluded from backup.
/// Call `cleanup()` on app start, lock, and sign-out.
final class AttachmentTempStore: @unchecked Sendable {
    static let shared = AttachmentTempStore()

    private let root: URL = FileManager.default.temporaryDirectory
        .appending(path: "kwattach", directoryHint: .isDirectory)

    func write(_ data: Data, suggestedName: String) throws -> URL {
        let folder = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = sanitize(suggestedName)
        let url = folder.appending(path: name)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableURL = url
        try mutableURL.setResourceValues(values)
        return url
    }

    func delete(_ url: URL) {
        // Delete the containing folder (which has only this file).
        let folder = url.deletingLastPathComponent()
        try? FileManager.default.removeItem(at: folder)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: root)
    }

    private func sanitize(_ name: String) -> String {
        // Keep the extension, replace path-unsafe characters.
        let ext = (name as NSString).pathExtension
        let base = (name as NSString).deletingPathExtension
        let safeBase = base.unicodeScalars.map { c in
            CharacterSet.alphanumerics.union(.init(charactersIn: "-_. ")).contains(c) ? String(c) : "_"
        }.joined().prefix(80)
        let safeName = ext.isEmpty ? String(safeBase) : "\(safeBase).\(ext)"
        return safeName.isEmpty ? "attachment" : safeName
    }
}
