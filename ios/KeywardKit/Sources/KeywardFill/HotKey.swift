#if os(macOS)
public struct HotKey: Hashable, Sendable {
    public struct Modifiers: OptionSet, Hashable, Sendable {
        /// Carbon's bits.
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }
        public static let command = Modifiers(rawValue: 1 << 8), shift = Modifiers(rawValue: 1 << 9)
        public static let option = Modifiers(rawValue: 1 << 11), control = Modifiers(rawValue: 1 << 12)
    }

    /// The key's place on the keyboard, whatever the layout.
    public let keyCode: UInt32
    public let modifiers: Modifiers

    public init(keyCode: UInt32, _ modifiers: Modifiers) { (self.keyCode, self.modifiers) = (keyCode, modifiers) }

    /// ⌘⇧L.
    public static let fill = HotKey(keyCode: 37, [.command, .shift])
}

public enum HotKeyError: Error, Equatable, Sendable {
    /// Another application holds the combination for itself alone. One that merely listens to it, as
    /// the old keyward does, is no conflict to the system: it stops hearing the key while we hold it.
    case taken
    /// It is one of the shortcuts in System Settings › Keyboard.
    case takenBySystem
    case failed(Int32)
}

@MainActor public protocol HotKeySystem {
    func isSystemShortcut(_ key: HotKey) -> Bool
    func add(_ key: HotKey, _ pressed: @escaping @MainActor () -> Void) throws(HotKeyError) -> UInt32
    func remove(_ id: UInt32)
}

/// The one global hotkey of the fill.
@MainActor public final class FillHotKey {
    private let system: any HotKeySystem
    private var held: (key: HotKey, id: UInt32)?
    private var action: @MainActor () -> Void = {}

    public var key: HotKey? { held?.key }

    public init(system: any HotKeySystem = CarbonHotKeys()) { self.system = system }

    /// Takes the place of the key held before, which stays when the new one is refused.
    public func register(_ key: HotKey = .fill, pressed: @escaping @MainActor () -> Void) throws(HotKeyError) {
        if held?.key != key {
            if system.isSystemShortcut(key) { throw .takenBySystem }
            let id = try system.add(key) { [weak self] in self?.action() }
            unregister()
            held = (key, id)
        }
        action = pressed
    }

    public func unregister() {
        if let held { system.remove(held.id) }
        held = nil
    }
}
#endif
