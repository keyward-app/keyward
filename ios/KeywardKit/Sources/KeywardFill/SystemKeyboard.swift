#if os(macOS)
import Carbon.HIToolbox
import CoreGraphics
import Foundation

public struct SystemKeyboard: FillKeyboard {
    public init() {}

    /// On the main thread: the system's count is not safe to change from two at once, and our own password fields change it there.
    public func setSecure(_ on: Bool) { DispatchQueue.main.sync { _ = on ? EnableSecureEventInput() : DisableSecureEventInput() } }
    public var isSecure: Bool { IsSecureEventInputEnabled() }

    public func type(_ text: String) throws(FillError) {
        for part in Self.chunks(text) {
            try post(Self.events(part, key: 0), between: 0)
            Thread.sleep(forTimeInterval: 0.012)
        }
    }

    public func press(_ character: Character) throws(FillError) {
        try post(Self.events(String(character), key: Self.key(for: character)), between: 0.01)
        Thread.sleep(forTimeInterval: 0.01)
    }

    public func selectAll() throws(FillError) {
        try post(Self.events(nil, key: CGKeyCode(kVK_ANSI_A), flags: .maskCommand), between: 0.01)
        Thread.sleep(forTimeInterval: 0.03)
    }

    public func pressReturn() throws(FillError) { try post(Self.events(nil, key: CGKeyCode(kVK_Return)), between: 0.01) }

    private func post(_ events: [CGEvent], between seconds: TimeInterval) {
        for (i, event) in events.enumerated() {
            if i > 0, seconds > 0 { Thread.sleep(forTimeInterval: seconds) }
            event.post(tap: .cghidEventTap)
        }
    }

    // MARK: events

    /// An event carries at most twenty UTF-16 units.
    static func chunks(_ text: String) -> [String] {
        var out: [String] = [], part = String.UnicodeScalarView(), length = 0
        for scalar in text.unicodeScalars {
            let units = UTF16.width(scalar)
            if length + units > 16 {
                out.append(String(part))
                (part, length) = (String.UnicodeScalarView(), 0)
            }
            part.append(scalar)
            length += units
        }
        return part.isEmpty ? out : out + [String(part)]
    }

    /// Digits go out on keys of their own: boxes for a code often look at which key it was.
    static func key(for character: Character) -> CGKeyCode {
        let digits = [kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
        return character.isASCII ? character.wholeNumberValue.map { CGKeyCode(digits[$0]) } ?? 0 : 0
    }

    /// The key down and up. The flags are set outright: the source takes the keys held for real, and with
    /// ⌘⇧ still down after the hotkey the whole text would go out as shortcuts.
    static func events(_ text: String?, key: CGKeyCode, flags: CGEventFlags = []) throws(FillError) -> [CGEvent] {
        let source = CGEventSource(stateID: .hidSystemState)
        var out: [CGEvent] = []
        for isDown in [true, false] {
            guard let source, let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: isDown) else { throw .keyboard }
            event.flags = flags
            if let text {
                let units = Array(text.utf16)
                event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            }
            out.append(event)
        }
        return out
    }
}
#endif
