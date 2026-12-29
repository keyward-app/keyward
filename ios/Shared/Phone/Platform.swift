import KeywardKit
import Security
import UIKit

/// What the phone does in its own way. `Mac/Platform` has the same names for the Mac.
enum Platform {
    static let service = "app.keyward"

    /// The directory that the app shares with AutoFill.
    static var container: URL? { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Shared.group) }

    /// Everything this app and its extension keep in the keychain: they see no other keys.
    static func eraseKeys() throws {
        let status = SecItemDelete([kSecClass: kSecClassGenericPassword, kSecUseDataProtectionKeychain: true] as CFDictionary)
        if status != errSecSuccess, status != errSecItemNotFound { throw VaultError.keychain(status) }
    }

    /// `seconds` of zero: until something else is copied.
    @MainActor static func copy(_ text: String, for seconds: Double, shared: Bool) {
        var options: [UIPasteboard.OptionsKey: Any] = [.localOnly: !shared]
        if seconds > 0 { options[.expirationDate] = Date.now.addingTimeInterval(seconds) }
        UIPasteboard.general.setItems([["public.utf8-plain-text": text]], options: options)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    @MainActor static var pasted: String? { UIPasteboard.general.string }
    @MainActor static func emptyClipboard() { UIPasteboard.general.items = [] }
}
