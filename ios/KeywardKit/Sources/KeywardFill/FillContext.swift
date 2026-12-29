#if os(macOS)
import Foundation
import KeywardKit

/// What a field is for, as far as its role and its captions say.
public enum FieldKind: String, Sendable {
    case password, username, totp, card, text
    /// Not something a character can be typed into, or not known to be.
    case unknown
}

/// The login field of a proven login form: its caption, and whether the caption
/// itself says so or the field was taken for want of any other.
public struct LoginPair: Equatable, Sendable {
    public let label: String
    public let named: Bool
}

/// The field with the focus. What it holds is not read.
public struct FillField: Equatable, Sendable {
    public let kind: FieldKind
    public let role: String
    public let label: String
    /// How many one-character boxes the code is split across; 0 for an ordinary field.
    public var cells = 0
    /// Set only when the form around the field is proven to be a login.
    public var login: LoginPair?
}

/// What was in front of the person when the hotkey was pressed.
public struct FillContext: Equatable, Sendable {
    public let app: String
    public let bundleID: String
    public let pid: pid_t
    /// The page the field lies in: the innermost frame, which is who gets the keystrokes.
    public var url: String?
    public var field: FillField?
    /// The window's title: the window is raised by it before typing.
    public var window: String?

    /// For a person to read; items are matched by `url`.
    public var domain: String? { url.flatMap(PageAddress.domain) }

    /// "Definitely nowhere to type", not "typing is allowed": the key was pressed by
    /// hand, and swallowing it over an unfamiliar role is worse than a window too many.
    var hasNowhereToType: Bool {
        let buttons: Set = ["AXButton", "AXPopUpButton", "AXMenuButton", "AXCheckBox", "AXRadioButton", "AXMenuItem", "AXMenuBarItem", "AXLink",
                            "AXImage", "AXSlider", "AXTabGroup", "AXScrollBar", "AXToolbar", "AXDisclosureTriangle"]
        guard let role = field?.role.split(separator: "/").first else { return false }
        return buttons.contains(String(role))
    }

    /// Is `now` still the place the person chose an item for?
    func isStill(_ now: FillContext) -> Bool {
        pid == now.pid && bundleID == now.bundleID && PageAddress.sameOrigin(url, now.url) && (field == nil || field?.kind == now.field?.kind)
    }
}

extension FillContext {
    /// The items of the page in front, and all the others that can be typed. An application
    /// has no address, so none of its items are known. In a card's field the cards come first.
    public func sort(_ items: [Item]) -> (here: [Item], others: [Item]) {
        let items = items.filter(\.isFillable), cards = field?.kind == .card ? items.filter { $0.kind == .card } : []
        let rest = items.filter { $0.kind != .card || cards.isEmpty }, sites = [url].compactMap { $0 }
        return (cards + rest.filter { $0.belongs(to: sites) }, rest.filter { !$0.belongs(to: sites) })
    }

    /// The login is not saved for the page in front, or the page of a browser did not say what it is. An application has no
    /// address to compare with, and a card belongs to no site.
    public func isStranger(_ item: Item) -> Bool {
        guard item.kind != .card else { return false }
        if let url { return !item.belongs(to: [url]) }
        return PageAddress.script(for: bundleID) != nil
    }

    #if DEBUG
    /// An invented page, for looking at the panel without another application.
    public static func demo(app: String, url: String?, kind: FieldKind, isLogin: Bool) -> FillContext {
        FillContext(app: app, bundleID: "", pid: 0, url: url, field: FillField(kind: kind, role: "AXTextField", label: "", login: isLogin ? LoginPair(label: "", named: true) : nil))
    }
    #endif
}

enum PageAddress {
    static func domain(_ url: String) -> String? { url.contains("://") ? SiteMatch.host(url).flatMap { $0.contains(".") ? $0 : nil } : nil }

    /// A page may change its own path while the person picks an item; another origin is another page.
    static func sameOrigin(_ a: String?, _ b: String?) -> Bool {
        func origin(_ text: String) -> [String]? {
            guard let url = URL(string: text), let scheme = url.scheme?.lowercased() else { return nil }
            return [scheme, url.host()?.lowercased() ?? "", String(url.port ?? ["http": 80, "https": 443][scheme] ?? 0)]
        }
        guard let a, let b else { return a == nil && b == nil }
        return a == b || (origin(a) != nil && origin(a) == origin(b))
    }

    /// Browsers whose tab can be asked for its address through AppleScript.
    static func script(for bundleID: String) -> String? {
        let tab: String
        switch bundleID {
        case "com.apple.Safari", "com.apple.SafariTechnologyPreview": tab = "current tab"
        case "com.google.Chrome", "com.google.Chrome.canary", "company.thebrowser.Browser", "com.brave.Browser", "com.microsoft.edgemac",
             "com.vivaldi.Vivaldi", "org.chromium.Chromium", "com.operasoftware.Opera": tab = "active tab"
        default: return nil
        }
        return "tell application id \"\(bundleID)\" to get URL of \(tab) of front window"
    }
}

/// Words of somebody else's page, in whatever language it is: not our text and not translated.
enum FieldWords {
    static let password = ["password", "парол"]
    static let code = ["code", "otp", "2fa", "verification", "код"]
    static let login = ["mail", "login", "user", "account", "phone", "логин", "почт", "телефон"]
    static let search = ["search", "filter", "find", "поиск", "найти"]

    static func any(_ words: [String], in text: String) -> Bool {
        let low = text.lowercased()
        return words.contains { low.contains($0) }
    }
}

/// A login form, proven step by step rather than guessed: exactly one password field
/// (a second one means signing up or changing it), before it a field captioned as a login
/// or the only candidate there is, and the focus on one of the two.
struct LoginProof: Equatable {
    struct Slot: Sendable {
        let role: String, secure: Bool, captions: String, focused: Bool
    }

    let user: Int, password: Int, named: Bool

    init(user: Int, password: Int, named: Bool) { (self.user, self.password, self.named) = (user, password, named) }

    init?(_ fields: [Slot]) {
        let secure = fields.indices.filter { fields[$0].secure }
        guard secure.count == 1, let password = secure.first else { return nil }
        let candidates = fields[..<password].indices.filter {
            ["AXTextField", "AXComboBox"].contains(fields[$0].role) && !FieldWords.any(FieldWords.search, in: fields[$0].captions)
        }
        let named = candidates.last { FieldWords.any(FieldWords.login + ["name", "identifier"], in: fields[$0].captions) }
        guard let user = named ?? (candidates.count == 1 ? candidates[0] : nil), fields[user].focused || fields[password].focused else { return nil }
        self.init(user: user, password: password, named: named != nil)
    }
}
#endif
