import Foundation
import KeywardKit
import SwiftUI

/// `-demo locked|vault|signin`: a vault of invented items that leaves nothing behind. Debug builds only: in the others it is always off.
/// Also `-demoItem <name>`, `-demoSection <name>`, `-demoQuery <text>`, `-demoNew YES`, `-demoSize 800x600`, `-demoLook light|dark`, `-demoPalette <name>`, `-demoShot <file.png>`, which draws the window and quits.
/// The password is `demo`.
enum Demo {
    #if DEBUG
    static let isOn = UserDefaults.standard.string(forKey: "demo") != nil
    #else
    static let isOn = false
    #endif
    static let domain = "app.keyward.mac.demo"
    static let folder = FileManager.default.temporaryDirectory.appending(path: "\(domain)-\(ProcessInfo.processInfo.processIdentifier)")

    private static let keychains = Kept()

    /// One for each name while the app runs.
    static func keychain(_ slot: String) -> Keychain { keychains.take(slot) }

    private final class Kept: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String: Keychain] = [:]

        func take(_ slot: String) -> Keychain {
            lock.withLock {
                if let one = all[slot] { return one }
                let one = Keychain.inMemory()
                all[slot] = one
                return one
            }
        }
    }
}

#if DEBUG
extension Demo {
    /// Before anything reads the settings.
    static func prepare() {
        guard isOn, let defaults = UserDefaults(suiteName: domain) else { return }
        defaults.removePersistentDomain(forName: domain)
        let asked = UserDefaults.standard
        defaults.set(true, forKey: "biometricOffered")
        // No answers of real servers in pictures of invented items.
        defaults.set(false, forKey: "icons")
        for (from, to) in [("demoLook", "appearance"), ("demoPalette", "palette")] { if let value = asked.string(forKey: from) { defaults.set(value, forKey: to) } }
    }

    @MainActor static func open(_ model: AppModel, _ desk: Desk) async {
        guard isOn, model.phase == .signedOut else { return }
        let asked = UserDefaults.standard, what = asked.string(forKey: "demo")
        if let size = asked.string(forKey: "demoSize")?.split(separator: "x").compactMap({ Double($0) }), size.count == 2 {
            NSApp.windows.first?.setContentSize(NSSize(width: size[0], height: size[1]))
        }
        if what != "signin" {
            do {
                let vault = try await Vault.createDemo(storage: Shared.storage, email: "anna@example.com", password: "demo", file: Data(items.utf8),
                                                       files: ["Passport": [("passport.pdf", 482_113), ("visa.jpg", 1_920_400)]],
                                                       organization: "Studio", collection: "Common", shared: ["Figma", "Studio Wi-Fi"], trashed: ["Old forum"])
                await model.signedIn(vault)
            } catch { model.problem = describe(error); return }
            model.offersBiometric = false
            model.space = .all
            if what == "locked" { await model.lockByHand() } else {
                let sections: [String: Desk.Section] = ["codes": .codes, "passkeys": .passkeys, "files": .files, "folders": .folders, "trash": .trash, "settings": .settings, "favorites": .favorites]
                if let section = asked.string(forKey: "demoSection").flatMap({ sections[$0] }) { desk.section = section }
                desk.query = asked.string(forKey: "demoQuery") ?? ""
                if let name = asked.string(forKey: "demoItem") { desk.item = model.items.first { $0.name == name }?.id }
                if asked.bool(forKey: "demoNew") { desk.add(.login, model) }
            }
        }
        if let path = asked.string(forKey: "demoShot") {
            try? await Task.sleep(for: .seconds(2))
            picture(to: URL(fileURLWithPath: path))
            // An open sheet would hold up the usual way out.
            exit(0)
        }
    }

    /// The window draws itself, its frame and traffic lights too: a picture by the system needs the permission to record the screen.
    @MainActor private static func picture(to file: URL) {
        guard let window = NSApp.windows.first(where: \.isVisible), let view = (window.attachedSheet ?? window).contentView?.superview,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: file)
    }

    private static let items = """
    {"folders":[{"id":"h","name":"Home"},{"id":"w","name":"Work"},{"id":"t","name":"Travel"}],"items":[
    {"type":1,"name":"GitHub","favorite":true,"folderId":"w","notes":"The recovery codes are in the safe.","login":{"username":"anna-dev","password":"mR7#kv2!Qz9pLw","totp":"JBSWY3DPEHPK3PXP","uris":[{"uri":"https://github.com"},{"uri":"https://gist.github.com"}]},"fields":[{"type":0,"name":"Team","value":"Platform"},{"type":1,"name":"Token","value":"example-token-1234"}],"passwordHistory":[{"password":"old-password-1","lastUsedDate":"2026-03-04T10:00:00.000Z"}]},
    {"type":1,"name":"Google","favorite":true,"folderId":"h","login":{"username":"anna@example.com","password":"tidal-Copper-94-lantern","totp":"GEZDGNBVGY3TQOJQ","uris":[{"uri":"https://accounts.google.com"}]}},
    {"type":1,"name":"Spotify","folderId":"h","login":{"username":"anna@example.com","password":"password1","uris":[{"uri":"https://spotify.com"}]}},
    {"type":1,"name":"Netflix","folderId":"h","login":{"username":"anna@example.com","password":"Vq8-river-stone","uris":[{"uri":"https://netflix.com"}]}},
    {"type":1,"name":"Notion","folderId":"w","login":{"username":"anna@example.com","password":"k2N!paperplane77","uris":[{"uri":"https://notion.so"}]}},
    {"type":1,"name":"Booking","folderId":"t","reprompt":1,"login":{"username":"anna@example.com","password":"harbor-Lamp-20","uris":[{"uri":"https://booking.com"}]},"notes":"Loyalty number inside."},
    {"type":3,"name":"Visa Gold","folderId":"h","card":{"cardholderName":"ANNA EXAMPLE","brand":"Visa","number":"4111111111111111","expMonth":"8","expYear":"2030","code":"123"}},
    {"type":4,"name":"Passport","folderId":"t","identity":{"firstName":"Anna","lastName":"Example","passportNumber":"X0000000","email":"anna@example.com","phone":"+1 555 0100","city":"Springfield","country":"US"}},
    {"type":2,"name":"Alarm at home","folderId":"h","notes":"Panel by the door. Thirty seconds to type the code.","secureNote":{"type":0}},
    {"type":5,"name":"Home server","folderId":"w","sshKey":{"privateKey":"not a real key","publicKey":"ssh-ed25519 AAAAexample anna@example","keyFingerprint":"SHA256:example"}},
    {"type":1,"name":"Figma","login":{"username":"studio@example.com","password":"Shared-canvas-51","uris":[{"uri":"https://figma.com"}]}},
    {"type":1,"name":"Studio Wi-Fi","login":{"username":"studio","password":"blue-kettle-808"}},
    {"type":1,"name":"Old forum","login":{"username":"anna","password":"qwerty"}}]}
    """
}
#endif
