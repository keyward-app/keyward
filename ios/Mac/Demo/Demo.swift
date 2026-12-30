import Foundation
import KeywardDesk
import KeywardKit
import SwiftUI

/// `-demo locked|vault|signin`: a vault of invented items that leaves nothing behind. Debug builds only: in the others it is always off.
/// Also `-demoItem <start of its name>`, `-demoSection <name>`, `-demoQuery <text>`, `-demoPage <name>` (what a link of the middle column opens), `-demoSecrets <seconds of the pause>` (every show is confirmed), `-demoPlugin`, `-demoDaemon <state>`, `-demoService none|old|update|stopped` (else it runs), `-demoShell verify`, `-demoMap <start of its name>` (with `-demoMapAccess YES` the one of the people), `-demoFind YES`, `-demoKeys down,cmd+f` (presses them and prints the state), `-demoNew YES`, `-demoMerge <start of a name>` (with `-demoMergeGo YES` it is carried out), `-demoGenerate YES`, `-demoFill pick|search|stranger|guarded|password|locked|noaccess|notice` (the panel over an invented page), `-demoHotKey YES` (takes the shortcut of filling, which is otherwise left to the real keyward), `-demoSize 800x600`, `-demoLook light|dark`, `-demoPalette <name>`, `-demoShot <file.png>`, which draws the window and quits, and `-demoHidden YES`, with which nothing of it ever comes on the screen (`DemoHidden`).
/// The password is `demo`.
enum Demo {
    #if DEBUG
    static let isOn = UserDefaults.standard.string(forKey: "demo") != nil
    static let takesHotKey = UserDefaults.standard.bool(forKey: "demoHotKey")
    static let showsAccess = isOn && UserDefaults.standard.bool(forKey: "demoMapAccess")
    /// Nothing of it comes on the screen. Glass is not drawn in memory, and takes what is around it along: the buttons are those of macOS 15.
    static let isHidden = isOn && UserDefaults.standard.bool(forKey: "demoHidden")
    #else
    static let isOn = false
    static let isHidden = false
    static let takesHotKey = false
    static let showsAccess = false
    #endif
    private static let family = "app.keyward.mac.demo"
    /// Of this run alone: an open window follows its settings, so two demos over the same ones would repaint each other.
    static let domain = "\(family)-\(ProcessInfo.processInfo.processIdentifier)"
    static let folder = FileManager.default.temporaryDirectory.appending(path: domain)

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
    /// The recorded answers speak of a key of the vault by a name of their own.
    @MainActor static var deployKey = ""

    /// Before anything reads the settings.
    @MainActor static func prepare() {
        DemoHidden.begin()
        guard isOn, let defaults = UserDefaults(suiteName: domain) else { return }
        sweep()
        defaults.removePersistentDomain(forName: domain)
        let asked = UserDefaults.standard
        defaults.set(true, forKey: "biometricOffered")
        // No answers of real servers in pictures of invented items.
        defaults.set(false, forKey: "icons")
        for (from, to) in [("demoLook", "appearance"), ("demoPalette", "palette")] { if let value = asked.string(forKey: from) { defaults.set(value, forKey: to) } }
    }

    /// The settings of demos that have ended. One that ends leaves its own to the next.
    private static func sweep() {
        let files = FileManager.default, folder = files.urls(for: .libraryDirectory, in: .userDomainMask)[0].appending(path: "Preferences")
        for name in (try? files.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix(family + "-") && name.hasSuffix(".plist") {
            let one = String(name.dropLast(6))
            guard let pid = pid_t(one.dropFirst(family.count + 1)), kill(pid, 0) != 0 else { continue }
            UserDefaults.standard.removePersistentDomain(forName: one)
            try? files.removeItem(at: folder.appending(path: name))
        }
    }

    @MainActor static func open(_ model: AppModel, _ desk: Desk, _ filler: Filler) async {
        guard isOn, model.phase == .signedOut else { return }
        let asked = UserDefaults.standard, what = asked.string(forKey: "demo")
        let size = (asked.string(forKey: "demoSize") ?? "1180x760").split(separator: "x").compactMap { Double($0) }
        if size.count == 2 {
            NSApp.windows.first(where: MainWindow.isMain)?.setContentSize(NSSize(width: size[0], height: size[1]))
        }
        if what != "signin" {
            do {
                let vault = try await Vault.createDemo(storage: Shared.storage, email: "anna@example.com", password: "demo", file: Data(items.utf8),
                                                       files: ["Passport": [("passport.pdf", 482_113), ("visa.jpg", 1_920_400)]],
                                                       organization: "Studio", collection: "Common", shared: ["Figma", "Studio Wi-Fi"], trashed: ["Old forum"], aged: ["Notion": "2024-05-20T10:00:00.000Z"])
                deployKey = try await vault.snapshot().items.first { $0.name == "Prod deploy key" }?.id ?? ""
                await model.signedIn(vault)
            } catch { model.problem = describe(error); return }
            model.offersBiometric = false
            model.space = .all
            if asked.object(forKey: "demoSecrets") != nil { Shared.defaults.set(SecretRule(isOn: true, pause: asked.integer(forKey: "demoSecrets")).stored, forKey: Shared.key("secretRule", model.slot)) }
            if what == "locked" { await model.lockByHand() } else {
                let sections: [String: Desk.Section] = ["codes": .codes, "passkeys": .passkeys, "files": .files, "folders": .folders, "trash": .trash, "settings": .settings, "favorites": .favorites,
                                                         "safety": .safety, "reused": .security(.reused), "duplicates": .security(.duplicates), "expired": .security(.expired), "expiring": .security(.expiring), "old": .security(.old), "weak": .security(.weak)]
                if let section = asked.string(forKey: "demoSection").flatMap({ sections[$0] }) { desk.section = section }
                desk.query = asked.string(forKey: "demoQuery") ?? ""
                if let name = asked.string(forKey: "demoItem") { desk.item = model.items.first { $0.name.hasPrefix(name) }?.id }
                if let page = asked.string(forKey: "demoPage").flatMap({ page($0, model) }) { desk.show(page, UUID()) }
                if asked.bool(forKey: "demoFind") { desk.find() }
                if asked.bool(forKey: "demoNew") { desk.add(.login, model) }
                if let name = asked.string(forKey: "demoMap") { desk.mapped = model.items.first { $0.name.hasPrefix(name) }.map { Desk.MapSeed(id: $0.id) } }
                if let plugin = asked.string(forKey: "demoPlugin") { await show(plugin, desk) }
                if let name = asked.string(forKey: "demoMerge") {
                    while desk.safety.health == nil { try? await Task.sleep(for: .milliseconds(50)) }
                    model.items.first { $0.name.hasPrefix(name) }.map { desk.merge($0.id) }
                }
            }
        }
        if asked.bool(forKey: "demoGenerate") { desk.generates = true }
        if let state = asked.string(forKey: "demoFill") { filler.demo(state) }
        if let panel = filler.shownWindow, let keys = asked.string(forKey: "demoKeys") { press(keys.split(separator: ",").map(String.init), in: panel, filler) }
        else if let keys = asked.string(forKey: "demoKeys") { await press(keys.split(separator: ",").map(String.init), model, desk) }
        if let path = asked.string(forKey: "demoShot") {
            if let window = mainWindow { DemoHidden.looksActive(window) }
            try? await Task.sleep(for: .seconds(2))
            picture(of: filler.shownWindow, to: URL(fileURLWithPath: path))
            // An open sheet would hold up the usual way out.
            exit(0)
        }
    }

    /// `-demoPlugin ssh`, with `-demoPlace <id>` (`root` is the plugin itself) and `-demoRoute <route>`; `-demoPlugin none` is the card of the daemon's state.
    @MainActor private static func show(_ plugin: String, _ desk: Desk) async {
        guard plugin != "none" else { return desk.section = .plugins }
        desk.section = .plugin(plugin)
        let hub = desk.plugins.hub, asked = UserDefaults.standard
        for _ in 0..<60 where hub.places[plugin] == nil && hub.plugin(plugin)?.isEnabled != false { try? await Task.sleep(for: .milliseconds(50)) }
        guard let place = asked.string(forKey: "demoPlace") else { return }
        desk.plugins.go(plugin, .place(place == "root" ? "" : place))
        if let route = asked.string(forKey: "demoRoute") { hub.store(plugin, place == "root" ? "" : place)?.open(route) }
    }

    /// Straight into the panel: it is not to take the keyboard from whoever sits here.
    @MainActor private static func press(_ keys: [String], in panel: NSWindow, _ filler: Filler) {
        let codes: [String: UInt16] = ["down": 125, "up": 126, "esc": 53, "tab": 48, "return": 36]
        for key in keys {
            let word = key.replacing("cmd+", with: "")
            guard let code = codes[word], let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: key.hasPrefix("cmd+") ? .command : [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                                       windowNumber: panel.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code) else { continue }
            panel.sendEvent(event)
            print(key, "| chosen", filler.picker?.item?.name ?? "-", "| mode", filler.picker?.mode.map { "\($0)" } ?? "-", "| phase", filler.flow.phase, "| panel", panel.isVisible)
        }
    }

    /// `down,cmd+f,…`: presses the keys in the window and prints after each what is open. No copying: the clipboard belongs to whoever sits here.
    @MainActor private static func press(_ keys: [String], _ model: AppModel, _ desk: Desk) async {
        let named: [String: (String, UInt16)] = ["down": ("\u{F701}", 125), "up": ("\u{F700}", 126), "esc": ("\u{1B}", 53)]
        try? await Task.sleep(for: .seconds(1))
        NSApp.activate()
        try? await Task.sleep(for: .seconds(1))
        print("active", NSApp.isActive, "| key window", NSApp.keyWindow != nil, "| main window", NSApp.mainWindow != nil)
        for key in keys {
            // The system asks the menus itself, but only those of the active app.
            for menu in NSApp.mainMenu?.items ?? [] { if let sub = menu.submenu { sub.delegate?.menuNeedsUpdate?(sub) } }
            try? await Task.sleep(for: .milliseconds(200))
            let word = key.replacing("cmd+", with: "").replacing("comma", with: ","), command = key.hasPrefix("cmd+")
            let (text, code) = named[word] ?? (word, 0)
            guard let window = mainWindow,
                  let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: command ? .command : [], timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code) else { return }
            if command, NSApp.mainMenu?.performKeyEquivalent(with: event) == true { print(key, "taken by the menu", terminator: " ") } else { NSApp.postEvent(event, atStart: false) }
            try? await Task.sleep(for: .milliseconds(700))
            let focus = window.firstResponder.map { String(describing: type(of: $0)).prefix(40) } ?? "-"
            print(key, "| phase", model.phase, "| section", desk.section, "| item", model.items.first { $0.id == desk.item }?.name ?? "-", "| sheet", window.attachedSheet != nil, "| focus", focus)
        }
        for menu in NSApp.mainMenu?.items ?? [] {
            if let sub = menu.submenu { sub.delegate?.menuNeedsUpdate?(sub) }
            menu.submenu?.update()
            for item in menu.submenu?.items ?? [] where !item.keyEquivalent.isEmpty { print("menu", item.title, item.keyEquivalentModifierMask.rawValue >> 16, item.keyEquivalent, item.isEnabled) }
        }
    }

    @MainActor private static func page(_ name: String, _ model: AppModel) -> AnyView? {
        switch name {
        case "account": AnyView(AccountSettingsView())
        case "password": AnyView(ChangePasswordView())
        case "kdf": AnyView(ChangeKdfView())
        case "sessions": AnyView(SessionsView())
        case "organizations": AnyView(OrganizationsView())
        case "organization": model.snapshot?.organizations.first.map { AnyView(OrganizationView(id: $0.id, deleting: .constant(nil))) }
        case "collection-new": AnyView(NameCollection(organizationID: "", collection: nil))
        case "collection-rename": model.snapshot?.collections.first.map { AnyView(NameCollection(organizationID: $0.organizationID ?? "", collection: $0)) }
        case "collection-delete": model.snapshot?.collections.first.map { AnyView(EraseCollection(organizationID: $0.organizationID ?? "", collection: $0)) }
        case "email": AnyView(ChangeEmailView())
        case "email-code": AnyView(ChangeEmailView(asked: "new@example.com"))
        case "purge": AnyView(PurgeView())
        case "transfer": AnyView(TransferView())
        case "export": AnyView(ExportView())
        case "import": AnyView(ImportFileView())
        case "unlocking": AnyView(UnlockingSettings(slot: model.slot))
        case "look": AnyView(LookSettings())
        case "clipboard": AnyView(ClipboardSettings())
        case "trap": AnyView(TrapSettings())
        case "filling": AnyView(FillSettings())
        case "service": AnyView(ServiceSettings())
        case "shelf": AnyView(PluginShelf())
        case "browsers": AnyView(BrowserSettings())
        case "generator": AnyView(GeneratorView())
        case "words": AnyView(GeneratorView(ofWords: true))
        case "export-csv": AnyView(ExportView(table: true))
        case "sshkey": AnyView(EditorView(draft: ItemDraft(new: .sshKey)))
        case "sshkey-edit": model.items.first { $0.kind == .sshKey }.map { AnyView(EditorView(draft: ItemDraft(editing: $0))) }
        case "sshkey-import": AnyView(ImportSSHKey { _ in })
        case "recovery": AnyView(RecoveryCodeView())
        case "twofactor": AnyView(TwoFactorView())
        case "files": model.items.first { $0.name == "Passport" }.map { AnyView(AttachmentsScreen(item: $0) { $0() }) }
        default: nil
        }
    }

    /// A scroll view on glass is left out of the drawing: its content is drawn over it apart.
    @available(macOS 26, *)
    @MainActor private static func onGlass(_ view: NSView, _ whole: NSView, _ context: NSGraphicsContext, glass: Bool = false) {
        if glass, let content = (view as? NSScrollView)?.documentView, let part = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
            content.cacheDisplay(in: content.bounds, to: part)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            // Only what is in sight, on a plain ground instead of the glass.
            let seen = view.convert(view.bounds, to: nil).intersection(view.window?.contentLayoutRect ?? .infinite)
            view.effectiveAppearance.performAsCurrentDrawingAppearance { NSColor(Theme.gutter).setFill() }
            seen.fill()
            NSBezierPath(rect: seen).addClip()
            part.draw(in: content.convert(content.bounds, to: nil), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
        }
        for one in view.subviews { onGlass(one, whole, context, glass: glass || view is NSGlassEffectView) }
    }

    /// What lies where, for a part that a picture leaves out.
    @MainActor private static func tree(_ view: NSView, _ depth: Int) {
        if view.frame.width > 40, view.frame.height > 40 || depth < 6 { print(String(repeating: " ", count: depth) + "\(type(of: view)) \(view.convert(view.bounds, to: nil)) \(view.isHidden ? "hidden" : "") \(view.alphaValue)") }
        for one in view.subviews { tree(one, depth + 1) }
    }

    private typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?

    /// An app may take a picture of its own window as the screen shows it, glass too, but not while the screen is locked:
    /// then the window draws itself, without glass and materials.
    @MainActor private static func screen(_ window: NSWindow) -> NSBitmapImageRep? {
        guard (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool != true,
              let found = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        let shown = window.attachedSheet ?? window
        return unsafeBitCast(found, to: Capture.self)(.null, 8, UInt32(shown.windowNumber), 1)?.takeRetainedValue().cropping(to: .infinite).map { NSBitmapImageRep(cgImage: $0) }
    }

    @MainActor private static var mainWindow: NSWindow? { NSApp.windows.first { $0.isVisible && MainWindow.isMain($0) } }

    @MainActor private static func picture(of asked: NSWindow?, to file: URL) {
        if !Demo.isHidden, let window = asked ?? mainWindow, let seen = screen(window) {
            try? seen.representation(using: .png, properties: [:])?.write(to: file)
            return
        }
        guard let window = asked ?? mainWindow, let view = (window.attachedSheet ?? window).contentView?.superview,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        print("off-screen: without glass, so the sidebar and the glass buttons are not as the app shows them")
        view.cacheDisplay(in: view.bounds, to: bitmap)
        if CommandLine.arguments.contains("-demoTree") { tree(view, 0) }
        if #available(macOS 26, *), let context = NSGraphicsContext(bitmapImageRep: bitmap) { onGlass(view, view, context) }
        try? bitmap.representation(using: .png, properties: [:])?.write(to: file)
    }

    /// The month so many months from now, for cards that run out: an invented one must not get old.
    private static func month(_ ahead: Int) -> String {
        let date = Calendar(identifier: .gregorian).date(byAdding: .month, value: ahead, to: .now) ?? .now
        let parts = Calendar(identifier: .gregorian).dateComponents([.month, .year], from: date)
        return "\"expMonth\":\"\(parts.month ?? 1)\",\"expYear\":\"\(parts.year ?? 2030)\""
    }

    private static let items = """
    {"folders":[{"id":"h","name":"Home"},{"id":"w","name":"Work"},{"id":"t","name":"Travel"}],"items":[
    {"type":1,"name":"GitHub","favorite":true,"folderId":"w","notes":"The recovery codes are in the safe.","login":{"username":"anna-dev","password":"mR7#kv2!Qz9pLw","totp":"JBSWY3DPEHPK3PXP","uris":[{"uri":"https://github.com"},{"uri":"https://gist.github.com"}]},"fields":[{"type":0,"name":"Team","value":"Platform"},{"type":1,"name":"Token","value":"example-token-1234"}],"passwordHistory":[{"password":"old-password-1","lastUsedDate":"2026-03-04T10:00:00.000Z"}]},
    {"type":1,"name":"Google","favorite":true,"folderId":"h","login":{"username":"anna@example.com","password":"tidal-Copper-94-lantern","totp":"GEZDGNBVGY3TQOJQ","uris":[{"uri":"https://accounts.google.com"}]}},
    {"type":1,"name":"Spotify","folderId":"h","login":{"username":"anna@example.com","password":"kitten12","uris":[{"uri":"https://spotify.com"}]}},
    {"type":1,"name":"Netflix","folderId":"h","login":{"username":"anna@example.com","password":"Vq8-river-stone","uris":[{"uri":"https://netflix.com"}]}},
    {"type":1,"name":"Notion","folderId":"w","login":{"username":"anna@example.com","password":"k2N!paperplane77","uris":[{"uri":"https://notion.so"}]}},
    {"type":1,"name":"Booking","folderId":"t","reprompt":1,"login":{"username":"anna@example.com","password":"harbor-Lamp-20","uris":[{"uri":"https://booking.com"}]},"notes":"Loyalty number inside."},
    {"type":3,"name":"Visa Gold","folderId":"h","card":{"cardholderName":"ANNA EXAMPLE","brand":"Visa","number":"4111111111111111","expMonth":"8","expYear":"2030","code":"123"}},
    {"type":3,"name":"Travel card","folderId":"t","card":{"cardholderName":"ANNA EXAMPLE","brand":"Mastercard","number":"5555555555554444",\(month(2)),"code":"456"}},
    {"type":3,"name":"Old debit card","card":{"cardholderName":"ANNA EXAMPLE","brand":"Visa","number":"4012888888881881",\(month(-5)),"code":"789"}},
    {"type":1,"name":"Airbnb","folderId":"t","login":{"username":"anna@example.com","password":"kitten12","uris":[{"uri":"https://airbnb.com"}]}},
    {"type":1,"name":"GitHub (from the browser)","notes":"Work account.","login":{"username":"anna-dev","password":"older-Pass-word-55","uris":[{"uri":"https://github.com/login"}]},"fields":[{"type":0,"name":"Team","value":"Core"},{"type":1,"name":"Deploy key","value":"example-deploy-77"}]},
    {"type":4,"name":"Passport","folderId":"t","identity":{"firstName":"Anna","lastName":"Example","passportNumber":"X0000000","email":"anna@example.com","phone":"+1 555 0100","city":"Springfield","country":"US"}},
    {"type":2,"name":"Alarm at home","folderId":"h","notes":"Panel by the door. Thirty seconds to type the code.","secureNote":{"type":0}},
    {"type":5,"name":"Home server","folderId":"w","sshKey":{"privateKey":"not a real key","publicKey":"ssh-ed25519 AAAAexample anna@example","keyFingerprint":"SHA256:example"}},
    {"type":5,"name":"Prod deploy key","folderId":"w","sshKey":{"privateKey":"not a real key","publicKey":"ssh-ed25519 AAAAdeploy deploy@example","keyFingerprint":"SHA256:deploy"}},
    {"type":1,"name":"Figma","login":{"username":"studio@example.com","password":"Shared-canvas-51","uris":[{"uri":"https://figma.com"}]}},
    {"type":1,"name":"Studio Wi-Fi","login":{"username":"studio","password":"blue-kettle-808"}},
    {"type":1,"name":"Old forum","login":{"username":"anna","password":"qwerty"}}]}
    """
}
#endif
