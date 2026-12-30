#if os(macOS)
/// Who is asked before a secret goes to a person, and what the answer is worth. The questions themselves are the app's.
@MainActor public final class SecretCheck {
    public enum Answer: Sendable { case yes, no, needsPassword }

    /// How a person is asked. `true`: the protection would become weaker.
    public struct Ways {
        let finger: @MainActor (Bool) async -> Answer
        let password: @MainActor (Bool) async -> Bool

        public init(finger: @escaping @MainActor (Bool) async -> Answer, password: @escaping @MainActor (Bool) async -> Bool) { (self.finger, self.password) = (finger, password) }
    }

    private var pause: SecretPause
    private var isAsking = false
    private var isSpared = false

    public init(pause: SecretPause = SecretPause()) { self.pause = pause }

    public func asks(_ rule: SecretRule, strict: Bool = false) -> Bool { !isSpared && pause.asks(rule, strict: strict) }

    /// `refused` is told where nothing happens. The task is for whoever waits for the end.
    @discardableResult public func pass(_ rule: SecretRule, strict: Bool, _ ways: Ways, refused: @escaping () -> Void, _ work: @escaping () -> Void) -> Task<Void, Never>? {
        guard asks(rule, strict: strict) else { work(); return nil }
        return Task { if await confirm(ways, opensPause: !strict) { work() } else { refused() } }
    }

    public func spare(_ work: () -> Void) {
        isSpared = true
        defer { isSpared = false }
        work()
    }

    /// What makes it weaker is confirmed first, whatever the pause.
    public func allows(_ new: SecretRule, insteadOf old: SecretRule, _ ways: Ways) async -> Bool {
        guard new.weakens(old) else { return true }
        return await confirm(ways, opensPause: false, weakens: true)
    }

    /// The vault was locked or another one is taken: nothing confirmed before counts, nor an answer still to come.
    public func end() { pause.end() }

    private func confirm(_ ways: Ways, opensPause: Bool, weakens: Bool = false) async -> Bool {
        guard !isAsking else { return false }
        let question = pause.question
        switch await askFinger(ways, opensPause: opensPause, weakens: weakens) {
        case .yes: return true
        case .no: return false
        case .needsPassword:
            guard question == pause.question, !isAsking else { return false }
            isAsking = true
            defer { isAsking = false }
            guard await ways.password(weakens) else { return false }
            return pause.confirmed(question, opensPause: opensPause)
        }
    }

    public func askFinger(_ ways: Ways, opensPause: Bool = true, weakens: Bool = false) async -> Answer {
        guard !isAsking else { return .no }
        isAsking = true
        defer { isAsking = false }
        let question = pause.question
        switch await ways.finger(weakens) {
        case .yes: return pause.confirmed(question, opensPause: opensPause) ? .yes : .no
        case .needsPassword: return question == pause.question ? .needsPassword : .no
        case .no: return .no
        }
    }

    /// The panel of filling has a field of its own for the master password.
    public func checkInPanel(opensPause: Bool, _ check: () async throws -> Void) async throws -> Bool {
        let question = pause.question
        try await check()
        return pause.confirmed(question, opensPause: opensPause)
    }
}
#endif
