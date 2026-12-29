import KeywardKit
import Testing

@Suite struct LeavingTests {
    @Test(arguments: [-1, 0, 60, 14400] as [Double]) func aLockedScreenOfAMacLocksEveryVault(limit: Double) {
        #expect(Leaving.screen.locks(limit: limit, mac: true) && Leaving.screen.locksAll(mac: true))
        #expect(Leaving.screen.locks(limit: limit, mac: false) == (limit >= 0), "a phone keeps to the choice")
        #expect(!Leaving.away(.infinity).locksAll(mac: true) && !Leaving.screen.locksAll(mac: false))
    }

    @Test(arguments: [true, false]) func timeLocksOnlyWhereATimeIsSet(mac: Bool) {
        #expect(!Leaving.away(1_000_000).locks(limit: -1, mac: mac))
        #expect(Leaving.away(0).locks(limit: 0, mac: mac) && Leaving.away(60).locks(limit: 60, mac: mac) && !Leaving.away(59).locks(limit: 60, mac: mac))
    }
}
