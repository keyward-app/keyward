#if os(macOS)
import Testing
@testable import KeywardDesk

@MainActor @Suite struct SecretCheckTests {
    /// The person at the Mac: what is answered, and what was asked.
    @MainActor private final class Person {
        var finger = SecretCheck.Answer.yes, password = true
        var asked: [String] = []
        var meanwhile: () -> Void = {}

        var ways: SecretCheck.Ways {
            .init { weakens in
                self.asked.append(weakens ? "finger, weaker" : "finger")
                self.meanwhile()
                return self.finger
            } password: { weakens in
                self.asked.append(weakens ? "password, weaker" : "password")
                self.meanwhile()
                return self.password
            }
        }
    }

    private let check = SecretCheck(), person = Person()
    private let off = SecretRule(isOn: false, pause: 300), always = SecretRule.strictest, five = SecretRule(isOn: true, pause: 300)

    private func passes(_ rule: SecretRule, strict: Bool = false) async -> Bool {
        var done = 0, refused = 0
        await check.pass(rule, strict: strict, person.ways, refused: { refused += 1 }) { done += 1 }?.value
        #expect(done + refused == 1)
        return done == 1
    }

    @Test func offGoesOnAtOnce() {
        var done = false
        let task = check.pass(off, strict: true, person.ways, refused: {}) { done = true }
        #expect(done && task == nil && person.asked.isEmpty)
    }

    @Test func onWaitsForAYes() async {
        var done = false
        let task = check.pass(always, strict: false, person.ways, refused: {}) { done = true }
        #expect(!done, "nothing before the answer")
        await task?.value
        #expect(done && person.asked == ["finger"])
    }

    @Test func aNoStopsIt() async {
        person.finger = .no
        #expect(await !passes(always))
        #expect(person.asked == ["finger"], "a refused finger is not asked about once more")
    }

    @Test func withoutAFingerTheMasterPasswordIsAsked() async {
        person.finger = .needsPassword
        #expect(await passes(always))
        person.password = false
        #expect(await !passes(always))
        #expect(person.asked == ["finger", "password", "finger", "password"])
    }

    @Test func strictTakesNoNoticeOfThePauseNorOpensIt() async {
        #expect(await passes(five, strict: true))
        #expect(await passes(five))
        #expect(await passes(five))
        #expect(person.asked.count == 2)
        #expect(await passes(five, strict: true))
        #expect(person.asked.count == 3)
    }

    @Test func aRefusalOpensNoPause() async {
        person.finger = .no
        #expect(await !passes(five))
        #expect(check.asks(five))
    }

    @Test func onlyWeakeningIsAskedAboutAndThePauseDoesNotCount() async {
        for (new, old) in [(five, off), (always, five), (five, five)] { #expect(await check.allows(new, insteadOf: old, person.ways)) }
        #expect(person.asked.isEmpty)
        #expect(await passes(five))
        #expect(await check.allows(off, insteadOf: five, person.ways))
        (person.finger, person.password) = (.needsPassword, false)
        #expect(await !check.allows(five, insteadOf: always, person.ways))
        #expect(person.asked == ["finger", "finger, weaker", "finger, weaker", "password, weaker"])
    }

    @Test func aLockUnderTheQuestionThrowsTheAnswerAway() async {
        person.meanwhile = { [check] in check.end() }
        #expect(await !passes(five))
        #expect(await !check.allows(off, insteadOf: five, person.ways))
        person.finger = .needsPassword
        #expect(await !passes(five))
        #expect(!person.asked.contains("password"), "not of the next vault")
        #expect(check.asks(five))
    }

    @Test func aLockUnderThePasswordThrowsTheAnswerAway() async {
        person.finger = .needsPassword
        person.meanwhile = { [check, person] in if person.asked.last == "password" { check.end() } }
        #expect(await !passes(five))
        #expect(person.asked.last == "password" && check.asks(five))
    }

    @Test func aSecondQuestionDoesNotComeOverTheFirst() async {
        var second: Task<Void, Never>?, ran = 0
        person.meanwhile = { [check, person, always] in
            guard second == nil else { return }
            second = check.pass(always, strict: false, person.ways, refused: {}) { ran += 1 }
        }
        let ways = SecretCheck.Ways { weakens in
            person.asked.append("finger")
            person.meanwhile()
            await second?.value
            return .yes
        } password: { _ in false }
        await check.pass(always, strict: false, ways, refused: {}) { ran += 10 }?.value
        #expect(ran == 10 && person.asked == ["finger"])
    }

    @Test func sparedIsForOneTimeOnly() {
        check.spare { #expect(!check.asks(always)) }
        #expect(check.asks(always))
    }

    @Test func thePanelCountsUnlessItWasLockedMeanwhile() async throws {
        #expect(try await check.checkInPanel(opensPause: true) {})
        #expect(!check.asks(five))
        #expect(try await !check.checkInPanel(opensPause: true) { check.end() })
        #expect(check.asks(five))
    }
}
#endif
