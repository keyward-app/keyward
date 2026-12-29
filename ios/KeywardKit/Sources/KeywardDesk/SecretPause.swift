#if os(macOS)
import Foundation
import KeywardFill

/// Whether every show and copy of a secret has to be confirmed, and for how long one confirmation is enough.
public struct SecretRule: Codable, Equatable, Sendable {
    public var isOn: Bool
    /// In seconds from the last confirmation. 0: every time.
    public var pause: Int

    public init(isOn: Bool, pause: Int) { (self.isOn, self.pause) = (isOn, pause) }

    static let usual = SecretRule(isOn: false, pause: 300)
    private static let longest = 3600

    /// What was never set is off; what is there and cannot be read asks every time.
    public init(stored: Any?) {
        guard let stored else { self = .usual; return }
        let read = (stored as? Data).flatMap { try? JSONDecoder().decode(SecretRule.self, from: $0) }
        self = read.flatMap { (0...Self.longest).contains($0.pause) ? $0 : nil } ?? SecretRule(isOn: true, pause: 0)
    }

    public var stored: Data { Data(#"{"isOn":\#(isOn),"pause":\#(pause)}"#.utf8) }

    public func weakens(_ old: SecretRule) -> Bool { old.isOn && (!isOn || pause > old.pause) }
}

/// The time after a confirmation in which nobody is asked again. In memory only, so it does not outlive the app.
public struct SecretPause {
    private let now: () -> ContinuousClock.Instant
    private var confirmedAt: ContinuousClock.Instant?
    /// Stands for the vault as it is now: an answer to a question from before a lock is worth nothing.
    public private(set) var question = 0

    /// The usual clock goes on in sleep, and the time of day set by hand does not move it.
    public init(now: @escaping () -> ContinuousClock.Instant = { .now }) { self.now = now }

    /// `strict`: the pause does not count.
    public func asks(_ rule: SecretRule, strict: Bool = false) -> Bool {
        guard rule.isOn else { return false }
        guard !strict, let confirmedAt else { return true }
        return !(.zero..<(.seconds(rule.pause))).contains(confirmedAt.duration(to: now()))
    }

    /// False when the vault was locked or changed for another since the question.
    public mutating func confirmed(_ question: Int, opensPause: Bool = true) -> Bool {
        guard question == self.question else { return false }
        if opensPause { confirmedAt = now() }
        return true
    }

    public mutating func end() {
        question += 1
        confirmedAt = nil
    }
}

extension FillMode {
    /// A username is plain to see in every list. An own field may hold anything.
    public var isSecret: Bool { self != .username }
}
#endif
