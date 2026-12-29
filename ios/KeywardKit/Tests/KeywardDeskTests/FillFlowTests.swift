#if os(macOS)
import Testing
@testable import KeywardDesk
@testable import KeywardFill
@testable import KeywardKit

@Suite struct FillFlowTests {
    private let own = entry("Own", site: "https://example.com"), stranger = entry("Other", site: "https://other.org")
    private let guarded = entry("Guarded", site: "https://example.com", more: ["reprompt": 1])
    private let both = entry("Both", site: "https://other.org", more: ["reprompt": 1])

    private func opened() -> FillFlow {
        var flow = FillFlow()
        let ok1 = flow.pressed(context(), vault: .open, hasAccess: true)
        #expect(ok1)
        return flow
    }

    @Test func aPressWithNothingToFillShowsNothing() {
        var flow = FillFlow()
        let ok2 = !flow.pressed(nil, vault: .open, hasAccess: true) && flow.phase == .idle && !flow.isShown
        #expect(ok2)
        flow = opened()
        let ok3 = !flow.pressed(nil, vault: .open, hasAccess: true) && flow.phase == .picking && flow.context == context()
        #expect(ok3)
    }

    @Test func fromThePressToTheEnd() {
        var flow = opened()
        guard case .type(let pick, confirmed: false) = flow.pick(own, .both) else { Issue.record("it should type"); return }
        #expect(pick.itemID == "Own" && pick.mode == .both && flow.isShown)
        let ok4 = flow.pick(own, .both) == .none
        #expect(ok4, "a second Return does not type twice")
        flow.hidden()
        #expect(!flow.isShown)
        let ok5 = !flow.pressed(context(), vault: .open, hasAccess: true)
        #expect(ok5, "one thing at a time")
        let ok6 = flow.finished(nil) == .none && flow.phase == .idle
        #expect(ok6)
    }

    @Test func anItemOfAnotherSiteIsAskedAboutOnceMore() {
        var flow = opened()
        let ok7 = flow.pick(stranger, .password) == .none
        #expect(ok7)
        guard case .stranger = flow.phase else { Issue.record("no warning"); return }
        flow.back()
        #expect(flow.phase == .picking)
        _ = flow.pick(stranger, .password)
        guard case .type(_, confirmed: false) = flow.strangerConfirmed() else { Issue.record("it should type"); return }
    }

    @Test func aGuardedItemTypesOnlyAfterThePassword() {
        var flow = opened()
        let ok8 = flow.pick(guarded, .password) == .none
        #expect(ok8)
        let ok9 = flow.strangerConfirmed() == .none
        #expect(ok9)
        guard case .type(_, confirmed: true) = flow.passwordAccepted() else { Issue.record("it should type"); return }
    }

    /// The pause of the secrets is asked about only where the flow says to type without a confirmation, so it never stands for the password.
    @Test func aGuardedItemNeverComesToThePause() {
        var flow = opened()
        let ok = flow.pick(guarded, .password) == .none
        guard case .password(let pick) = flow.phase else { Issue.record("no question"); return }
        #expect(ok && pick.isGuarded)
    }

    @Test func aSecretThatWasNotConfirmedIsNotTyped() {
        var flow = opened()
        _ = flow.pick(own, .password)
        flow.declined()
        #expect(flow.phase == .picking && flow.failure == nil)
        let ok = flow.finished(nil) == .none && flow.phase == .picking
        #expect(ok)
    }

    @Test func withoutAFingerThePasswordConfirms() {
        var flow = opened()
        _ = flow.pick(own, .password)
        _ = flow.finished(.needsReprompt)
        guard case .password(let pick) = flow.phase else { Issue.record("no question"); return }
        #expect(!pick.isGuarded)
        guard case .type(_, confirmed: true) = flow.passwordAccepted() else { Issue.record("it should type"); return }
    }

    @Test func nothingIsDeclinedOnceItIsBeingTyped() {
        var flow = opened()
        _ = flow.pick(own, .password)
        flow.hidden()
        flow.declined()
        guard case .typing = flow.phase else { Issue.record("the typing was dropped"); return }
    }

    @Test func theWarningComesBeforeThePassword() {
        var flow = opened()
        _ = flow.pick(both, .password)
        let ok10 = flow.passwordAccepted() == .none
        #expect(ok10, "the password does not stand for the warning")
        let ok11 = flow.strangerConfirmed() == .none
        #expect(ok11)
        guard case .password = flow.phase else { Issue.record("no question"); return }
    }

    @Test func aLockedVaultIsOpenedInThePanel() {
        var flow = FillFlow()
        _ = flow.pressed(context(), vault: .locked, hasAccess: true)
        let ok12 = flow.phase == .locked && flow.pick(own, .both) == .none
        #expect(ok12)
        flow.vaultChanged(.open)
        #expect(flow.phase == .picking)
        _ = flow.pick(guarded, .password)
        flow.vaultChanged(.locked)
        #expect(flow.phase == .locked)
    }

    @Test func withoutThePermissionItIsAskedForFirst() {
        var flow = FillFlow()
        _ = flow.pressed(context(), vault: .open, hasAccess: false)
        flow.vaultChanged(.locked)
        #expect(flow.phase == .noAccess)
        flow.back()
        #expect(flow.phase == .idle)
    }

    @Test func aRefusalIsSaidWhereItIsSeen() {
        var flow = opened()
        _ = flow.pick(own, .both)
        let ok13 = flow.finished(.nothingToType) == .none && flow.phase == .picking && flow.failure == .nothingToType
        #expect(ok13)
        guard case .type(let pick, _) = flow.pick(own, .username) else { Issue.record("it should type"); return }
        #expect(flow.failure == nil)
        flow.hidden()
        let ok14 = flow.finished(.targetChanged) == .tell(.targetChanged, pick) && flow.phase == .idle
        #expect(ok14)
        flow = opened()
        _ = flow.pick(own, .both)
        _ = flow.finished(.noAccess)
        #expect(flow.phase == .noAccess)
    }

    @Test func goingAwayClosesThePanelButNotTheTyping() {
        var flow = opened()
        flow.close()
        #expect(flow.phase == .idle)
        flow = opened()
        _ = flow.pick(own, .both)
        flow.close(); flow.back(); flow.vaultChanged(.locked)
        guard case .typing = flow.phase else { Issue.record("the typing was dropped"); return }
        flow = opened()
        flow.back()
        #expect(flow.phase == .idle)
    }
}
#endif
