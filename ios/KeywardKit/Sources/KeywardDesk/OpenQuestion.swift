#if os(macOS)
/// Waits for one answer at a time. Questions have numbers: the check of a cancelled one may end when the next is already open.
@MainActor public final class OpenQuestion {
    private var number = 0
    private var waiting: CheckedContinuation<Bool, Never>?

    public init() {}

    public func ask(_ show: (Int) -> Void) async -> Bool {
        cancel()
        number += 1
        return await withCheckedContinuation {
            waiting = $0
            show(number)
        }
    }

    public func answer(_ yes: Bool, to number: Int) {
        guard number == self.number, let waiting else { return }
        self.waiting = nil
        waiting.resume(returning: yes)
    }

    public func cancel() { answer(false, to: number) }
}
#endif
