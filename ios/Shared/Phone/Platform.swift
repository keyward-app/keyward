import KeywardKit
import Security
import UIKit

/// What the phone does in its own way. `Mac/Platform` has the same names for the Mac.
enum Platform {
    /// The directory that the app shares with AutoFill.
    static var container: URL? { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Shared.group) }

    static var home: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0] }
    /// The app's own: a wipe empties it.
    static var temporary: URL { FileManager.default.temporaryDirectory }
    /// Of the settings.
    static var domain: String { Shared.hasGroup ? Shared.group : Bundle.main.bundleIdentifier! }

    /// `slot`: of an account, or another word for what belongs to none.
    static func keychain(_ slot: String) -> Keychain {
        Keychain(service: slot.isEmpty ? "app.keyward" : "app.keyward.\(slot)", accessGroup: Shared.hasGroup ? Shared.group : nil)
    }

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
