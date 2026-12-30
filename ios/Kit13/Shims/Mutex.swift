import os

/// `Synchronization.Mutex` of macOS 15 for the build for macOS 13.
final class Mutex<Value>: @unchecked Sendable {
    private let lock: OSAllocatedUnfairLock<Value>

    init(_ value: sending Value) { lock = OSAllocatedUnfairLock(uncheckedState: value) }

    func withLock<Result>(_ work: (inout Value) throws -> Result) rethrows -> Result { try lock.withLockUnchecked(work) }
}
