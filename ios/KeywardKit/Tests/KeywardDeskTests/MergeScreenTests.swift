#if os(macOS)
import Testing
@testable import KeywardDesk
@testable import KeywardKit

@Suite struct MergeScreenTests {
    private let a = entry("a", .login, ["username": "me", "password": "one"]), b = entry("b", .login, ["username": "me", "password": "two"], notes: "n"), c = entry("c", .login, ["username": "me", "password": "two"])
    private func name(_ slot: MergeSlot, _ item: String) -> String { "\(slot.key) \(item)" }

    private func compared(_ items: [Item]) -> MergeScreen {
        var screen = MergeScreen(items.map(\.id))
        screen.compared(Result { try MergeComparison(items) }, name: name)
        return screen
    }

    @Test func fromTheComparisonToTheEnd() {
        var screen = MergeScreen(["a", "b"])
        let ok1 = !screen.canMerge && screen.begin() == nil
        #expect(ok1)
        screen.compared(Result { try MergeComparison([a, b]) }, name: name)
        #expect(screen.canMerge && screen.keeper == "a" && screen.draft?.lines.count == 3)
        let ok2 = screen.begin() != nil && screen.isMerging
        #expect(ok2)
        let ok3 = screen.begin() == nil
        #expect(ok3, "a second press does not merge twice")
        screen.finished(nil)
        guard case .done = screen.phase else { Issue.record("not done"); return }
    }

    @Test func aProblemHoldsTheMergeBack() {
        var screen = compared([a, b])
        screen.change { $0.choose(.beside, for: .password, group: 1); $0.rename(.password, group: 1, to: " ") }
        let ok4 = screen.problem == .needsName && !screen.canMerge && screen.begin() == nil && !screen.isMerging
        #expect(ok4)
    }

    @Test func anotherKeptItemBeginsTheChoicesAnew() {
        var screen = compared([a, b])
        screen.change { $0.choose(.take, for: .password, group: 1) }
        screen.keep("b", name: name)
        #expect(screen.keeper == "b" && screen.draft?.keeper == "b" && screen.draft?.lines.first { $0.slot == .password }?.offers.first?.choice == .leave)
    }

    @Test func aMergeThatStoppedGoesOnWithWhatIsLeft() {
        var screen = compared([a, b, c])
        _ = screen.begin()
        screen.finished(MergeInterrupted(cause: APIError.unreachable("x"), trashed: ["b"]))
        guard case .stopped(_, halfway: true) = screen.phase else { Issue.record("not stopped"); return }
        #expect(screen.members == ["a", "c"] && !screen.canMerge)
        screen.again()
        screen.compared(Result { try MergeComparison([a, c]) }, name: name)
        #expect(screen.canMerge && screen.draft?.others == ["c"])
        _ = screen.begin()
        screen.finished(MergeInterrupted(cause: APIError.unreachable("x"), trashed: ["c"]))
        guard case .done = screen.phase else { Issue.record("nothing was left to do"); return }
    }

    @Test func aRefusalBeforeTheFirstWriteKeepsTheChoices() {
        var screen = compared([a, b])
        screen.change { $0.choose(.take, for: .password, group: 1) }
        _ = screen.begin()
        screen.finished(APIError.unreachable("x"))
        #expect(screen.canMerge && screen.failure != nil && screen.draft?.lines.first { $0.slot == .password }?.offers.first?.choice == .take)
        _ = screen.begin()
        #expect(screen.failure == nil)
        screen.finished(MergeError.changedSince)
        guard case .stopped(_, halfway: false) = screen.phase else { Issue.record("it has to be compared anew"); return }
    }

    @Test func whatCannotBeMergedMayBeLeftOut() {
        let locked = entry("b", more: ["edit": false])
        var screen = compared([a, locked, c])
        guard case .refused(let error) = screen.phase else { Issue.record("not refused"); return }
        #expect(screen.culprit(error) == "b")
        screen.leaveOut("b")
        guard case .comparing = screen.phase else { Issue.record("not compared anew"); return }
        #expect(screen.members == ["a", "c"] && screen.culprit(error) == nil)
        screen.leaveOut("c")
        #expect(screen.members.count == 2, "two are the least")
    }

    @Test func aValueIsFoundByTheFieldOfTheComparison() {
        let item = entry("x", .login, ["username": "me", "password": "one"], notes: "n", fields: [CustomField(kind: .hidden, name: "Token ", value: "t")])
        #expect(item.value(MergeSlot.custom("token")) == "t" && item.value(MergeSlot.notes) == "n" && item.value(MergeSlot.password) == "one" && item.value(MergeSlot.totp) == nil)
    }
}
#endif
