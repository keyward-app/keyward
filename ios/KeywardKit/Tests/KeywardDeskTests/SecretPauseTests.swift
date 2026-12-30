#if os(macOS)
import Foundation
import Synchronization
import Testing
@testable import KeywardDesk
@testable import KeywardFill

/// A clock that a test moves by hand.
private final class HandClock: Sendable {
    private let time = Mutex(ContinuousClock.now)
    var now: ContinuousClock.Instant { time.withLock { $0 } }
    func pass(_ seconds: Double) { time.withLock { $0 = $0.advanced(by: .seconds(seconds)) } }
}

@Suite struct SecretPauseTests {
    private let clock = HandClock()
    private let off = SecretRule.usual, always = SecretRule(isOn: true, pause: 0), five = SecretRule(isOn: true, pause: 300)

    private func confirmed() -> SecretPause {
        var pause = SecretPause { [clock] in clock.now }
        let ok = pause.confirmed(pause.question)
        #expect(ok)
        return pause
    }

    @Test func offByItselfAndAsksNothing() {
        #expect(SecretRule(stored: nil) == off && !off.isOn && off.pause == 300)
        #expect(!SecretPause().asks(off) && !SecretPause().asks(off, strict: true))
    }

    @Test func withoutAPauseItAsksEveryTime() {
        #expect(SecretPause().asks(always) && confirmed().asks(always))
    }

    @Test func insideThePauseItIsQuiet() {
        #expect(SecretPause().asks(five), "nothing was confirmed yet")
        let pause = confirmed()
        #expect(!pause.asks(five))
        clock.pass(299)
        #expect(!pause.asks(five))
        clock.pass(1)
        #expect(pause.asks(five), "the pause is over")
    }

    @Test func thePauseIsCountedFromTheConfirmationAndNotFromTheLastUse() {
        let pause = confirmed()
        for _ in 0..<3 { clock.pass(100); _ = pause.asks(five) }
        #expect(pause.asks(five))
    }

    /// `ContinuousClock` goes on while the Mac sleeps and does not know of the time of day; no other clock fits the type.
    @Test func sleepCounts() {
        let pause = confirmed()
        clock.pass(8 * 3600)
        #expect(pause.asks(SecretRule(isOn: true, pause: 3600)))
    }

    @Test func aClockGoneBackAsks() {
        let pause = confirmed()
        clock.pass(-1)
        #expect(pause.asks(five))
    }

    @Test func aLockEndsThePause() {
        var pause = confirmed()
        pause.end()
        #expect(pause.asks(five))
    }

    @Test func anAnswerThatCameAfterTheLockIsWorthNothing() {
        var pause = SecretPause { [clock] in clock.now }
        let question = pause.question
        pause.end()
        let ok = pause.confirmed(question)
        #expect(!ok && pause.asks(five))
    }

    @Test func whatIsAlwaysAskedAboutNeitherUsesThePauseNorOpensIt() {
        #expect(confirmed().asks(five, strict: true))
        var pause = SecretPause { [clock] in clock.now }
        let ok = pause.confirmed(pause.question, opensPause: false)
        #expect(ok && pause.asks(five))
    }

    @Test func onlyWeakeningNeedsAConfirmation() {
        let one = SecretRule(isOn: true, pause: 60)
        #expect(off.weakens(five) && off.weakens(always), "switched off")
        #expect(five.weakens(one) && one.weakens(always), "a longer pause")
        #expect(!one.weakens(five) && !always.weakens(five) && !five.weakens(five), "a shorter one")
        #expect(!five.weakens(off) && !SecretRule(isOn: true, pause: 3600).weakens(off), "switched on")
        #expect(SecretRule(isOn: false, pause: 0).weakens(one), "off is weaker whatever its pause")
    }

    @Test func aRuleThatCannotBeReadAsksEveryTime() {
        for rule in [five, always, off] { #expect(SecretRule(stored: rule.stored) == rule) }
        let broken: [Any] = [Data(), Data("{}".utf8), Data(#"{"isOn":true,"pause":-1}"#.utf8), Data(#"{"isOn":true,"pause":999999}"#.utf8), Data(#"{"isOn":false}"#.utf8), false, "off", 5]
        for stored in broken { #expect(SecretRule(stored: stored) == always, "\(stored)") }
    }

    /// The plain settings are open to everybody: from there it is only ever switched on, and only where nothing was set.
    @Test func aPlainRuleOnlySwitchesOn() {
        for rule in [five, always] { #expect(SecretRule.carried(rule.stored, over: nil) == rule) }
        #expect(SecretRule.carried(nil, over: nil) == nil && SecretRule.carried(off.stored, over: nil) == nil)
        #expect(SecretRule.carried("broken", over: nil) == always)
        for known in [five.stored, always.stored, off.stored, Data()] {
            for plain in [five, always, off] { #expect(SecretRule.carried(plain.stored, over: known) == nil) }
        }
    }

    @Test func whatIsTypedOfAnItemIsASecretButForTheUsername() {
        #expect(!FillMode.username.isSecret)
        for mode in [FillMode.both, .password, .totp, .card, .custom("Code word")] { #expect(mode.isSecret) }
    }
}
#endif
