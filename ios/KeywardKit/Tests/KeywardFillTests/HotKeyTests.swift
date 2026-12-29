#if os(macOS)
import Testing
@testable import KeywardFill

@MainActor private final class FakeHotKeys: HotKeySystem {
    var live: [UInt32: (key: HotKey, pressed: @MainActor () -> Void)] = [:]
    var taken: Set<HotKey> = [], system: Set<HotKey> = []
    private var next: UInt32 = 0

    func isSystemShortcut(_ key: HotKey) -> Bool { system.contains(key) }
    func add(_ key: HotKey, _ pressed: @escaping @MainActor () -> Void) throws(HotKeyError) -> UInt32 {
        if taken.contains(key) { throw .taken }
        next += 1
        live[next] = (key, pressed)
        return next
    }
    func remove(_ id: UInt32) { live[id] = nil }
}

@MainActor @Suite struct HotKeyTests {
    private let system = FakeHotKeys()
    private let other = HotKey(keyCode: 1, [.command, .option])

    @Test func theUsualKeyIsCommandShiftL() { #expect(HotKey.fill == HotKey(keyCode: 37, [.command, .shift])) }

    @Test func aKeyIsRegisteredAndGivenBack() throws {
        let hotKey = FillHotKey(system: system)
        var presses = 0
        try hotKey.register { presses += 1 }
        system.live.values.first?.pressed()
        #expect(presses == 1 && hotKey.key == .fill)
        hotKey.unregister()
        #expect(system.live.isEmpty && hotKey.key == nil)
    }

    @Test func aConflictIsReportedAndTheOldKeyStays() throws {
        let hotKey = FillHotKey(system: system)
        try hotKey.register {}
        system.taken = [other]
        #expect(throws: HotKeyError.taken) { try hotKey.register(other) {} }
        system.taken = []
        system.system = [other]
        #expect(throws: HotKeyError.takenBySystem) { try hotKey.register(other) {} }
        #expect(hotKey.key == .fill && system.live.count == 1)
    }

    @Test func anotherKeyTakesThePlaceOfTheOld() throws {
        let hotKey = FillHotKey(system: system)
        try hotKey.register {}
        try hotKey.register(other) {}
        #expect(system.live.values.map(\.key) == [other])
        // The same key again: only what it does changes.
        var pressed = false
        try hotKey.register(other) { pressed = true }
        system.live.values.first?.pressed()
        #expect(system.live.count == 1 && pressed)
    }
}

@Test func thePermissionIsAskedForOnlyOnRequest() {
    let mac = FakeMac([])
    #expect(FillPermission(mac).isGranted && mac.events.isEmpty)
    #expect(FillPermission(mac).request() && mac.events == ["ask"])
    mac.isGranted = false
    mac.events = []
    #expect(!FillPermission(mac).isGranted && mac.events.isEmpty)
    #expect(!FillPermission(mac).request() && mac.events == ["ask", "settings"])
}
#endif
