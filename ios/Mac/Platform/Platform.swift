import AppKit
import KeywardKit
import Security

/// What the Mac does in its own way; `Shared/Phone/Platform` has the same names for the phone.
enum Platform {
    private static let service = "app.keyward.mac"

    /// Nobody to share with: AutoFill would need an app group, and that a provisioning profile.
    static let container: URL? = nil

    /// Named after the app: outside the sandbox these folders are common to all programs.
    static var home: URL { Demo.isOn ? Demo.folder : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: service) }
    static var temporary: URL { Demo.isOn ? Demo.folder : FileManager.default.temporaryDirectory.appending(path: service) }
    static var domain: String { Demo.isOn ? Demo.domain : Bundle.main.bundleIdentifier! }

    static func keychain(_ slot: String) -> Keychain {
        Demo.isOn ? Demo.keychain(slot) : Keychain(service: slot.isEmpty ? service : "\(service).\(slot)", accessGroup: nil)
    }

    /// The keychain of a Mac holds the keys of every program, so only those under our names are asked for and removed.
    static func eraseKeys() throws {
        guard !Demo.isOn else { return }
        var found: CFTypeRef?
        let status = SecItemCopyMatching([kSecClass: kSecClassGenericPassword, kSecMatchLimit: kSecMatchLimitAll, kSecReturnAttributes: true] as CFDictionary, &found)
        if status == errSecItemNotFound { return }
        guard status == errSecSuccess else { throw VaultError.keychain(status) }
        let own = Set((found as? [[CFString: Any]] ?? []).compactMap { $0[kSecAttrService] as? String }.filter { $0 == service || $0.hasPrefix(service + ".") })
        for name in own {
            var status = errSecSuccess
            // On a Mac one call removes one key.
            while status == errSecSuccess { status = SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: name] as CFDictionary) }
            guard status == errSecItemNotFound else { throw VaultError.keychain(status) }
        }
    }

    // MARK: Clipboard

    /// Programs that keep a history of the clipboard leave out what is marked with these.
    private static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"), transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    @MainActor private static var clearing: Task<Void, Never>?
    @MainActor private static var ours: Int?

    /// `seconds` of zero: until something else is copied.
    @MainActor static func copy(_ text: String, for seconds: Double, shared: Bool) {
        let board = NSPasteboard.general
        board.prepareForNewContents(with: shared ? [] : .currentHostOnly)
        board.setString(text, forType: .string)
        board.setString("", forType: concealed)
        board.setString("", forType: transient)
        ours = board.changeCount
        // Not from under a sheet, and not the panel of quick search, which goes away by itself.
        if Shared.defaults.bool(forKey: "minimisesOnCopy"), let window = NSApp.keyWindow, MainWindow.isMain(window), window.attachedSheet == nil, window.sheetParent == nil { window.miniaturize(nil) }
        clearing?.cancel()
        guard seconds > 0 else { return }
        clearing = Task {
            guard (try? await Task.sleep(for: .seconds(seconds))) != nil else { return }
            clearOwn()
        }
    }

    /// The Mac has no clipboard with an end date: what is still ours goes by the clock, and when the app quits.
    @MainActor static func clearOwn() {
        guard let ours, NSPasteboard.general.changeCount == ours else { return }
        NSPasteboard.general.clearContents()
        self.ours = nil
    }

    @MainActor static var pasted: String? { NSPasteboard.general.string(forType: .string) }
    @MainActor static func emptyClipboard() { NSPasteboard.general.clearContents() }
    @MainActor static func hideKeyboard() {}
}

/// A Mac lets a program finish by itself; only its nap has to be put off.
@MainActor final class StayAwake {
    private var activity: (any NSObjectProtocol)?

    func begin() {
        if activity == nil { activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Files of the vault are on their way") }
    }

    func end() {
        activity.map(ProcessInfo.processInfo.endActivity)
        activity = nil
    }
}
