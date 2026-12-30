#if os(macOS)
import CoreGraphics
import Foundation
@testable import KeywardFill
@testable import KeywardKit

/// One thing on the fake screen.
final class Node: Hashable {
    let role: String
    var subrole = "", title = "", placeholder = "", domID = "", value = "", address: String?
    var origin = CGPoint.zero, size = CGSize(width: 200, height: 30)
    private(set) var children: [Node] = []
    weak var parent: Node?
    /// Whether the system says yes to a request for the focus, and whether the focus then moves.
    var agreesToFocus = true, takesFocus = true
    /// What the field makes of what was typed into it.
    var mask: (String) -> String = { $0 }
    /// A closed list's items: what is typed chooses the first that begins so.
    var choices: [String] = []

    init(_ role: String, _ children: [Node] = []) {
        self.role = role
        hold(children)
    }

    func hold(_ children: [Node]) {
        self.children = children
        children.forEach { $0.parent = self }
    }

    static func field(_ title: String = "", secure: Bool = false, y: Double = 0, x: Double = 0) -> Node {
        let node = Node("AXTextField")
        node.title = title
        node.subrole = secure ? "AXSecureTextField" : ""
        node.origin = CGPoint(x: x, y: y)
        return node
    }

    static func == (a: Node, b: Node) -> Bool { a === b }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

/// A Mac with one application, a keyboard and a clock: no real screen, key or second is touched.
/// The engine uses it from its own queue, one step after another.
final class FakeMac: FillScreen, FillKeyboard, FillPace, FillAccess, @unchecked Sendable {
    static let pid: pid_t = 500
    var inFront: FrontApp? = FrontApp(name: "Safari", bundleID: "com.apple.Safari", pid: FakeMac.pid)
    var isGranted = true
    let window: Node
    var focusedNode: Node?
    var tab: String?
    var time: TimeInterval = 0
    var log: [String] = []
    var events: [String] = []
    var secure = 0
    /// Everything typed while secure input was off.
    var typedInTheOpen = ""
    /// Runs before every key: the person, or a page, doing something in the middle of a fill.
    var beforeKey: ((FakeMac) -> Void)?
    var onActivate: ((FakeMac) -> Void)?
    private var replaces = false
    private var typedAhead = ""

    init(_ fields: [Node], focus: Node? = nil, at url: String? = "https://example.com/login") {
        let page = Node("AXWebArea", [Node("AXGroup", fields)])
        page.address = url
        window = Node("AXWindow", [page])
        window.title = "Sign in"
        focusedNode = focus ?? fields.first
    }

    var page: Node { window.children[0] }
    var form: Node { page.children[0] }

    func engine() -> FillEngine {
        FillEngine(screen: self, keyboard: self, access: self, pace: self, ownPID: 1) { [self] in log.append($0) }
    }

    // MARK: screen

    private func node(_ element: ScreenElement) -> Node { element.raw.base as! Node }

    func front() -> FrontApp? { inFront }
    func activate(_ pid: pid_t) { events.append("activate"); onActivate?(self) }
    func wake(_ pid: pid_t) {}
    func focused(in pid: pid_t) -> ScreenElement? { pid == Self.pid ? focusedNode.map { ScreenElement($0) } : nil }
    func windows(of pid: pid_t) -> [ScreenElement] { [ScreenElement(window)] }
    func text(_ element: ScreenElement, _ attribute: ScreenText) -> String {
        let node = node(element)
        return switch attribute {
        case .role: node.role
        case .subrole: node.subrole
        case .title: node.title
        case .placeholder: node.placeholder
        case .domID: node.domID
        case .value: node.value
        case .description, .roleDescription: ""
        }
    }
    func address(_ element: ScreenElement) -> String? { node(element).address }
    func parent(_ element: ScreenElement) -> ScreenElement? { node(element).parent.map { ScreenElement($0) } }
    func children(_ element: ScreenElement) -> [ScreenElement] { node(element).children.map { ScreenElement($0) } }
    func origin(_ element: ScreenElement) -> CGPoint? { node(element).origin }
    func size(_ element: ScreenElement) -> CGSize? { node(element).size }
    func focus(_ element: ScreenElement) -> Bool {
        let node = node(element)
        if node.takesFocus { focusedNode = node; replaces = false }
        return node.agreesToFocus
    }
    func raise(_ element: ScreenElement) -> Bool { events.append("raise \(node(element).title)"); return true }
    func tabAddress(_ bundleID: String) -> String? { tab }

    // MARK: keyboard

    private func key(_ text: String) {
        beforeKey?(self)
        if secure == 0 { typedInTheOpen += text }
        guard let node = focusedNode else { return }
        if !node.choices.isEmpty {
            typedAhead += text
            if let hit = node.choices.first(where: { $0.lowercased().hasPrefix(typedAhead.lowercased()) }) { node.value = hit }
            return
        }
        node.value = node.mask((replaces ? "" : node.value) + text)
        replaces = false
    }

    func setSecure(_ on: Bool) { secure += on ? 1 : -1; events.append(on ? "secure" : "open") }
    var isSecure: Bool { secure > 0 }
    func type(_ text: String) throws(FillError) { key(text) }
    func press(_ character: Character) throws(FillError) { key(String(character)) }
    func selectAll() throws(FillError) { replaces = true }
    func pressReturn() throws(FillError) { events.append("return") }

    // MARK: clock and permission

    func now() -> TimeInterval { time }
    func pause(_ milliseconds: Int) {
        time += Double(milliseconds) / 1000
        if milliseconds >= 1000 { typedAhead = "" }
    }
    func ask() { events.append("ask") }
    func openSettings() { events.append("settings") }
}

struct FakeRecord: ItemRecord {
    var values: [String: String] = [:]
    var fields: [CustomField] = []
    var notes: String? { nil }
    var passkeys: [Passkey] { [] }
    var passwordHistory: [(password: String, date: String)] { [] }
    var attachments: [Attachment] { [] }
    var passwordChanged: String? { nil }
    func mergeSource() -> MergeSource? { nil }
    func value(_ field: String) -> String? { values[field] }
}

func item(_ kind: ItemKind = .login, _ id: String = "i", sites: [SavedSite] = [], _ values: [String: String] = ["username": "me@example.com", "password": "hunter2-secret"],
          fields: [CustomField] = [], trashed: Bool = false, reprompt: Bool = false, canViewPassword: Bool = true) -> Item {
    Item(id: id, kind: kind, name: id, subtitle: "", sites: sites, organizationID: nil, folderID: nil, collectionIDs: [], isFavorite: false,
         isTrashed: trashed, needsReprompt: reprompt, canEdit: true, canViewPassword: canViewPassword, hasTOTP: values["totp"] != nil, hasPasskey: false,
         changed: "", record: FakeRecord(values: values, fields: fields))
}

let visa = ["number": "4111 1111 1111 1111", "code": "987", "cardholderName": "R C", "expMonth": "3", "expYear": "29"]

func cells(_ count: Int) -> [Node] {
    (0..<count).map {
        let box = Node.field("Required", x: Double($0) * 50)
        box.size = CGSize(width: 40, height: 40)
        box.mask = { String($0.prefix(1)) }
        return box
    }
}
#endif
