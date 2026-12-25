import KeywardKit
import Security
import UIKit

/// Leaves nothing of any account on this phone. The servers keep the vaults.
enum Wipe {
    /// Told to the running app when the wipe came from outside its screens.
    static let done = Notification.Name("keyward.wiped")

    /// `sparing`: the false vault takes the place of the real ones.
    @MainActor static func run(sparing: Bool = false) async throws {
        // Keys first: from here on the files are noise, even if the rest is interrupted.
        var failed: (any Error)?
        let status = SecItemDelete([kSecClass: kSecClassGenericPassword, kSecUseDataProtectionKeychain: true] as CFDictionary)
        if status != errSecSuccess, status != errSecItemNotFound { failed = VaultError.keychain(status) }
        let files = FileManager.default
        for folder in [Shared.base, files.temporaryDirectory] {
            for url in (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            where (folder != Shared.base || url.lastPathComponent.hasPrefix("vault")) && !(sparing && url.lastPathComponent == "vault-\(decoy)") {
                do { try files.removeItem(at: url) } catch { failed = failed ?? error }
            }
        }
        Shared.eraseDefaults()
        UIPasteboard.general.items = []
        await AutoFillIndex.clear()
        if sparing { try files.moveItem(at: Shared.base.appending(path: "vault-\(decoy)"), to: Shared.base.appending(path: "vault")) }
        else { NotificationCenter.default.post(name: done, object: nil) }
        if let failed { throw failed }
    }

    /// The trap: nothing below works until the user has set it up and turned it on.
    static var armed: Bool { Shared.defaults.bool(forKey: "trap") }

    /// Wrong passwords and PINs in a row that erase everything; 0 is never.
    static var limit: Int { armed ? Shared.defaults.integer(forKey: "wipeAfter") : 0 }

    /// What a stranger tries first. Looked at only after the real PIN has not matched, so an owner's own weak PIN still opens.
    static func isBait(_ typed: String) -> Bool {
        guard armed, Shared.defaults.bool(forKey: "trapPINs"), typed.count >= 4 else { return false }
        let digits = typed.compactMap(\.wholeNumberValue)
        guard digits.count == typed.count else { return false }
        let steps = Set(zip(digits, digits.dropFirst()).map { $1 - $0 })
        return steps.count == 1 && [-1, 0, 1].contains(steps.first!) || ["123123", "121212", "112233", "123321", "654321", "1234567890", "1212", "2580"].contains(typed)
    }
    private static let guards = Keychain(service: "app.keyward.guard", accessGroup: Shared.hasGroup ? Shared.group : nil)

    /// Counts the try before it is checked: closing the app does not give it back.
    @MainActor static func counting(_ unlock: @MainActor () async throws -> Void) async throws {
        guard limit > 0 else { return try await unlock() }
        let used = try guards.get("tries").flatMap { Int(String(decoding: $0, as: UTF8.self)) } ?? 0
        try guards.set(Data(String(used + 1).utf8), for: "tries")
        do {
            try await unlock()
            try guards.remove("tries")
        } catch {
            if used + 1 >= limit { return try await run() }
            throw error
        }
    }

    // MARK: The false vault

    /// A slot like the others, only not in the list.
    static let decoy = "0"

    /// Its password is the erase code. Nil when none was made.
    static func decoyVault() throws -> Vault? {
        let storage = Shared.storage(decoy)
        return try storage.account().map { try Vault(storage: storage, account: $0) }
    }

    /// The taps and holds that lead out of the false vault.
    static func way() throws -> String? { try guards.get("way").map { String(decoding: $0, as: UTF8.self) } }
    static func setWay(_ way: String) throws { try guards.set(Data(way.utf8), for: "way") }

    static func isCode(_ typed: String) async throws -> Bool {
        guard armed, let vault = try decoyVault() else { return false }
        do { try await vault.check(password: typed); return true } catch APIError.badPassword { return false }
    }
}
