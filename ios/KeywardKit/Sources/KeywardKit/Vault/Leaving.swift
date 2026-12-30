/// Why a vault may have to lock, against the time chosen for it: seconds, or below zero for never by time.
public enum Leaving: Equatable, Sendable {
    /// Nobody has used the app for so many seconds.
    case away(Double)
    /// The device was locked; a Mac also when it sleeps or another person takes it.
    case screen

    /// A phone forgets its keys with the app; a Mac app runs for weeks, so "never" is not to hold a vault open behind a locked screen.
    public func locksAll(mac: Bool) -> Bool { self == .screen && mac }

    public func locks(limit: Double, mac: Bool) -> Bool {
        guard limit >= 0 else { return locksAll(mac: mac) }
        return switch self {
        case .away(let seconds): seconds >= limit
        case .screen: true
        }
    }
}
