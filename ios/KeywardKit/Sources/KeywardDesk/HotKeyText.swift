#if os(macOS)
import Carbon.HIToolbox
import KeywardFill

extension HotKey {
    /// As the settings keep it.
    public var stored: String { "\(keyCode)+\(modifiers.rawValue)" }

    public init?(stored: String) {
        let parts = stored.split(separator: "+").compactMap { UInt32($0) }
        guard parts.count == 2 else { return nil }
        self.init(keyCode: parts[0], Modifiers(rawValue: parts[1]))
    }

    /// The combination is taken from every application, so one that people type or that most of them use is refused:
    /// it takes two modifiers, one of them not Shift, or a function key.
    public var isUsable: Bool {
        let held = [Modifiers.command, .option, .control].count { modifiers.contains($0) }
        return Self.functionKeys[Int(keyCode)] != nil || held >= 2 || (held == 1 && modifiers.contains(.shift))
    }

    /// `⇧⌘L`, in the order of the menus. `letter` tells what the current layout has on a key.
    @MainActor public func text(letter: @MainActor (UInt32) -> String? = HotKey.letter) -> String {
        let signs = [(Modifiers.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")].filter { modifiers.contains($0.0) }.map(\.1).joined()
        return signs + (Self.functionKeys[Int(keyCode)] ?? Self.named[Int(keyCode)] ?? letter(keyCode)?.uppercased() ?? "№\(keyCode)")
    }

    private static let functionKeys = [kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10",
                                       kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19"]
    private static let named = [kVK_Space: "␣", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Escape: "⎋", kVK_LeftArrow: "←", kVK_RightArrow: "→",
                                kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟"]

    /// By the Latin layout, as the menus write their shortcuts.
    @MainActor public static func letter(_ keyCode: UInt32) -> String? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var dead: UInt32 = 0, length = 0, out = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes { bytes in
            UCKeyTranslate(bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                           OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, out.count, &length, &out)
        }
        guard status == noErr, length > 0 else { return nil }
        return String(utf16CodeUnits: out, count: length)
    }
}
#endif
