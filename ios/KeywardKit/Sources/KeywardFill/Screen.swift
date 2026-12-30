#if os(macOS)
import CoreGraphics
import Foundation

public struct FrontApp: Equatable, Sendable {
    public let name: String, bundleID: String, pid: pid_t

    public init(name: String, bundleID: String, pid: pid_t) { (self.name, self.bundleID, self.pid) = (name, bundleID, pid) }
}

/// A thing on the screen: a handle that is compared and handed back, never looked into.
public struct ScreenElement: Hashable, @unchecked Sendable {
    let raw: AnyHashable
    init(_ raw: some Hashable) { self.raw = AnyHashable(raw) }
}

public enum ScreenText: String, Sendable {
    case role = "AXRole", subrole = "AXSubrole", title = "AXTitle", description = "AXDescription", placeholder = "AXPlaceholderValue"
    case roleDescription = "AXRoleDescription", domID = "AXDOMIdentifier"
    /// Read only from a card's fields, to see whether a mask took what was typed.
    case value = "AXValue"
}

/// Other applications' windows, as Accessibility shows them. Called from the engine's own queue.
public protocol FillScreen: Sendable {
    func front() -> FrontApp?
    func activate(_ pid: pid_t)
    /// Chromium builds no tree for a page until it is asked to.
    func wake(_ pid: pid_t)
    func focused(in pid: pid_t) -> ScreenElement?
    func windows(of pid: pid_t) -> [ScreenElement]
    func text(_ element: ScreenElement, _ attribute: ScreenText) -> String
    /// A web area's address.
    func address(_ element: ScreenElement) -> String?
    func parent(_ element: ScreenElement) -> ScreenElement?
    func children(_ element: ScreenElement) -> [ScreenElement]
    func origin(_ element: ScreenElement) -> CGPoint?
    func size(_ element: ScreenElement) -> CGSize?
    func focus(_ element: ScreenElement) -> Bool
    func raise(_ element: ScreenElement) -> Bool
    /// The address of a known browser's front tab, for when the page itself does not say.
    func tabAddress(_ bundleID: String) -> String?
}

/// Keys pressed for the application in front.
public protocol FillKeyboard: Sendable {
    /// While on, no other process's event tap sees the keys. Counted: every on needs its off.
    func setSecure(_ on: Bool)
    var isSecure: Bool { get }
    /// As text, whatever the layout.
    func type(_ text: String) throws(FillError)
    /// One character as a key of its own.
    func press(_ character: Character) throws(FillError)
    func selectAll() throws(FillError)
    func pressReturn() throws(FillError)
}

public protocol FillPace: Sendable {
    func now() -> TimeInterval
    func pause(_ milliseconds: Int)
}

/// The Accessibility permission.
public protocol FillAccess: Sendable {
    var isGranted: Bool { get }
    /// Shows the system's own question and puts the application on its list.
    func ask()
    func openSettings()
}

public struct FillPermission: Sendable {
    private let access: any FillAccess

    public init(_ access: any FillAccess = SystemAccess()) { self.access = access }

    /// Asks nobody anything. Not told of a change: read it again when the application becomes active.
    public var isGranted: Bool { access.isGranted }

    /// From a person's own click only. The settings are opened too: the switch is there.
    @discardableResult public func request() -> Bool {
        access.ask()
        guard !access.isGranted else { return true }
        access.openSettings()
        return false
    }
}
#endif
