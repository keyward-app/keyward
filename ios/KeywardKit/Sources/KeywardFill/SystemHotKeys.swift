#if os(macOS)
import Carbon.HIToolbox

/// Hot keys through Carbon, still the only call for them. They need no permission.
@MainActor public final class CarbonHotKeys: HotKeySystem {
    private static let signature: OSType = 0x6B77_666C // kwfl
    private static var actions: [UInt32: @MainActor () -> Void] = [:]
    private static var next: UInt32 = 1
    private static var isListening = false

    private var refs: [UInt32: EventHotKeyRef] = [:]

    public nonisolated init() {}

    public func isSystemShortcut(_ key: HotKey) -> Bool {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr, let all = list?.takeRetainedValue() as? [[String: Any]] else { return false }
        return all.contains {
            $0[kHISymbolicHotKeyEnabled as String] as? Bool == true && $0[kHISymbolicHotKeyCode as String] as? UInt32 == key.keyCode
                && $0[kHISymbolicHotKeyModifiers as String] as? UInt32 == key.modifiers.rawValue
        }
    }

    public func add(_ key: HotKey, _ pressed: @escaping @MainActor () -> Void) throws(HotKeyError) -> UInt32 {
        try Self.listen()
        let id = Self.next
        var ref: EventHotKeyRef?
        // Exclusive: only so does the system report a conflict, and one press never opens two windows.
        let status = RegisterEventHotKey(key.keyCode, key.modifiers.rawValue, EventHotKeyID(signature: Self.signature, id: id),
                                         GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &ref)
        guard status != OSStatus(eventHotKeyExistsErr) else { throw .taken }
        guard status == noErr, let ref else { throw .failed(status) }
        Self.next += 1
        Self.actions[id] = pressed
        refs[id] = ref
        return id
    }

    public func remove(_ id: UInt32) {
        if let ref = refs.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
        Self.actions[id] = nil
    }

    private static func listen() throws(HotKeyError) {
        guard !isListening else { return }
        var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &id)
            let (signature, number) = (id.signature, id.id)
            // Carbon delivers to the application's target on the main thread.
            return MainActor.assumeIsolated {
                guard status == noErr, signature == CarbonHotKeys.signature, let action = CarbonHotKeys.actions[number] else { return OSStatus(eventNotHandledErr) }
                action()
                return noErr
            }
        }, 1, &kind, nil, nil)
        guard status == noErr else { throw .failed(status) }
        isListening = true
    }
}
#endif
