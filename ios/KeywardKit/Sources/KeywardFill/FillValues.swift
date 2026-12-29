#if os(macOS)
import Foundation
import KeywardKit

public enum FillError: Error, Equatable, Sendable {
    /// There is no Accessibility permission.
    case noAccess
    /// The field's name marks it as never to be typed.
    case excluded
    case noSuchField
    /// The organization shares the item without showing its password.
    case passwordHidden
    /// The item asks for the master password first.
    case needsReprompt
    /// The chosen field is empty.
    case nothingToType
    /// No application was in front, or keyward itself was.
    case noTarget
    /// Both values go only into a form proven to be a login.
    case noLoginForm
    /// Another application, page or field is in front now. What was typed before that stays.
    case targetChanged
    /// The system would not make a key event.
    case keyboard
}

/// What to type. The person picks it, or takes what the field in front asks for.
public enum FillMode: Hashable, Sendable {
    case both, username, password, totp
    /// The whole card, each field of the payment form getting its own part.
    case card
    /// One of the item's own fields, by name.
    case custom(String)

    /// A name with an underscore in front is the person's own mark: shown and copied, never typed.
    public static func mayType(custom name: String) -> Bool {
        !name.hasPrefix("_") && !name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("kw-")
    }

    /// In the order they are offered. `both` works only where the context has `field.login`.
    public static func offered(by item: Item) -> [FillMode] {
        guard item.isFillable else { return [] }
        if item.kind == .card { return [.card] }
        return (item.canViewPassword ? [.both, .username, .password] : [.username]) + (item.hasTOTP ? [.totp] : [])
            + item.typedFields.map { .custom($0.name) }
    }

    /// What the field in front asks for among what the item offers, or the item's first that fits one field.
    public static func wanted(_ item: Item, in context: FillContext) -> FillMode? {
        let offered = offered(by: item), isLogin = context.field?.login != nil
        let wants: [FillMode] = switch context.field?.kind {
        case .totp: [.totp]
        case .password: [.password]
        case .card: [.card]
        case .username: isLogin ? [.both, .username] : [.username]
        case .text, .unknown, nil: isLogin ? [.both] : []
        }
        return wants.first(where: offered.contains) ?? offered.first { $0 != .both || isLogin }
    }

    /// For the log: without the name of the person's own field.
    var plain: String { if case .custom = self { "custom" } else { "\(self)" } }
}

extension Item {
    var isFillable: Bool { !isTrashed && (kind == .login || kind == .card) }
    var typedFields: [CustomField] { fields.filter { ($0.kind == .text || $0.kind == .hidden) && FillMode.mayType(custom: $0.name) } }
}

struct CardValues {
    let number: String, code: String?, holder: String?
    /// The month as `MM` and the year as `YYYY`.
    let expiry: (month: String, year: String)?

    init(_ item: Item) throws(FillError) {
        func value(_ name: String) -> String? { item.value(name).flatMap { $0.isEmpty ? nil : $0 } }
        guard let number = item.value("number") else { throw .noSuchField }
        self.number = number
        code = value("code")
        holder = value("cardholderName")
        let month = value("expMonth")?.trimmingCharacters(in: .whitespaces) ?? "", year = value("expYear")?.trimmingCharacters(in: .whitespaces) ?? ""
        expiry = month.isEmpty || year.isEmpty ? nil : (month.count == 1 ? "0" + month : month, year.count == 2 ? "20" + year : year)
    }
}

/// The secrets of one fill, taken from the item before our window goes away: a refusal still
/// has somewhere to be shown. Says nothing of what it holds when printed or dumped.
public struct FillValues: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    enum Content: Sendable { case login(user: String, password: String), text(String), code(String), card(CardValues) }

    let content: Content
    let mode: FillMode

    /// `confirmed`: the master password has just been typed, for an item that asks for it.
    public init(_ item: Item, _ mode: FillMode, confirmed: Bool = false) throws(FillError) {
        if case .custom(let name) = mode, !FillMode.mayType(custom: name) { throw .excluded }
        if !item.canViewPassword, mode == .password || mode == .both { throw .passwordHidden }
        guard FillMode.offered(by: item).contains(mode) else { throw .noSuchField }
        guard confirmed || !item.needsReprompt else { throw .needsReprompt }
        func value(_ name: String) throws(FillError) -> String {
            guard let value = item.value(name) else { throw .noSuchField }
            return value
        }
        let isEmpty: Bool
        switch mode {
        case .both:
            let user = try value("username"), password = try value("password")
            (content, isEmpty) = (.login(user: user, password: password), user.isEmpty && password.isEmpty)
        case .username, .password:
            let text = try value(mode == .username ? "username" : "password")
            (content, isEmpty) = (.text(text), text.isEmpty)
        case .totp:
            guard let totp = item.totp else { throw .noSuchField }
            (content, isEmpty) = (.code(totp.code()), false)
        case .card:
            let card = try CardValues(item)
            (content, isEmpty) = (.card(card), card.number.isEmpty)
        case .custom(let name):
            let text = item.typedFields.first { $0.name == name }?.value ?? ""
            // Like a code: an own field may be asked for in boxes too.
            (content, isEmpty) = (.code(text), text.isEmpty)
        }
        guard !isEmpty else { throw .nothingToType }
        self.mode = mode
    }

    public var description: String { "FillValues" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: []) }
}
#endif
