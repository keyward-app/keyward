import Combine
import Foundation

/// Observation of our own for macOS 13, whose system has none. The macros are the compiler's: what they write asks for
/// `Observation.ObservationRegistrar` and `Observation.Observable`, and a type of this name is found before the module.
public enum Observation {
    public protocol Observable {}

    /// Every change is told twice: to who follows that very property, and to every view that holds something observed. The views are told
    /// only of what somebody has read since they were told last: nobody shows the rest, and the time of the last touch changes with every
    /// step of the wheel. Told once, they are all to be drawn, so nothing is lost until one of them has been and has read it again.
    public struct ObservationRegistrar: Sendable {
        private let followers = Followers()

        public init() {}

        public func access<Subject: Observable, Member>(_: Subject, keyPath: KeyPath<Subject, Member>) {
            followers.read(keyPath)
            guard Thread.isMainThread else { return }
            Reading.now?.note(followers, keyPath)
        }

        public func willSet<Subject: Observable, Member>(_: Subject, keyPath: KeyPath<Subject, Member>) {
            if followers.tell(keyPath) { Pulse.shared.beat() }
        }

        public func didSet<Subject: Observable, Member>(_: Subject, keyPath _: KeyPath<Subject, Member>) {}

        public func withMutation<Subject: Observable, Member, T>(of subject: Subject, keyPath: KeyPath<Subject, Member>, _ mutation: () throws -> T) rethrows -> T {
            willSet(subject, keyPath: keyPath)
            defer { didSet(subject, keyPath: keyPath) }
            return try mutation()
        }
    }

    /// `withObservationTracking`: `onChange` is called once, before the first change of anything `apply` reads. On the main thread alone, as all of ours is.
    public static func track<T>(_ apply: () -> T, onChange: @escaping @Sendable () -> Void) -> T {
        let reading = Reading(onChange), outer = Reading.now
        Reading.now = reading
        defer { Reading.now = outer }
        return apply()
    }

    fileprivate final class Reading: @unchecked Sendable {
        nonisolated(unsafe) static var now: Reading?
        private let lock = NSLock()
        private var onChange: (@Sendable () -> Void)?
        private var places: [(Followers, AnyKeyPath)] = []

        init(_ onChange: @escaping @Sendable () -> Void) { self.onChange = onChange }

        func note(_ followers: Followers, _ key: AnyKeyPath) {
            guard followers.add(self, key) else { return }
            lock.withLock { places.append((followers, key)) }
        }

        func fire() {
            let (work, left) = lock.withLock { () -> ((@Sendable () -> Void)?, [(Followers, AnyKeyPath)]) in
                defer { (onChange, places) = (nil, []) }
                return (onChange, places)
            }
            for (followers, key) in left { followers.drop(self, key) }
            work?()
        }
    }

    fileprivate final class Followers: @unchecked Sendable {
        private let lock = NSLock()
        private var readings: [AnyKeyPath: [ObjectIdentifier: Reading]] = [:]
        private var seen: Set<AnyKeyPath> = []

        func read(_ key: AnyKeyPath) { lock.withLock { _ = seen.insert(key) } }

        func add(_ reading: Reading, _ key: AnyKeyPath) -> Bool {
            lock.withLock { readings[key, default: [:]].updateValue(reading, forKey: ObjectIdentifier(reading)) == nil }
        }

        func drop(_ reading: Reading, _ key: AnyKeyPath) { lock.withLock { _ = readings[key]?.removeValue(forKey: ObjectIdentifier(reading)) } }

        /// True when it has been read since the last change of it.
        func tell(_ key: AnyKeyPath) -> Bool {
            let (all, wasSeen) = lock.withLock { (readings.removeValue(forKey: key), seen.remove(key) != nil) }
            all?.values.forEach { $0.fire() }
            return wasSeen
        }
    }
}

/// What makes the views of the build for macOS 13 draw again. One for all: a view reads objects through other objects,
/// and a change that one of them missed would leave an old state on the screen, a lock among them.
public final class Pulse: ObservableObject, @unchecked Sendable {
    public static let shared = Pulse()
    /// Never beats: for a value of the system, which SwiftUI follows itself.
    public static let still = Pulse()
    public let objectWillChange = ObservableObjectPublisher()

    fileprivate func beat() {
        if Thread.isMainThread { objectWillChange.send() } else { DispatchQueue.main.async { self.objectWillChange.send() } }
    }
}
