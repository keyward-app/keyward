import Foundation
import LocalAuthentication
import Security
import Testing
@testable import KeywardKit

@Suite struct KeychainTests {
    @Test func memoryKeepsNothingOutsideItself() throws {
        let one = Keychain.inMemory(), other = Keychain.inMemory(), copy = one
        try one.set(Data([1]), for: "pin")
        #expect(try copy.get("pin") == Data([1]))
        #expect(try other.get("pin") == nil)
        try one.set(Data([2]), for: "pin")
        #expect(try one.get("pin") == Data([2]))
        try copy.remove("pin")
        try copy.remove("pin")
        #expect(try one.get("pin") == nil)
    }

    #if os(macOS)
    /// Keys of a stricter class cannot be made while the screen of the machine is locked, so the tests use a looser one.
    private func lock(_ data: Data, _ flags: SecAccessControlCreateFlags) throws -> BiometricLock {
        try BiometricLock(data, accessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, flags: flags, state: nil)
    }

    @Test(.enabled(if: BiometricLock.isAvailable)) func theChipOpensWhatItSealed() throws {
        let key = Data((0..<64).map { UInt8($0) })
        let stored = try JSONEncoder().encode(lock(key, .privateKeyUsage))
        #expect(!stored.contains(key))
        #expect(try JSONDecoder().decode(BiometricLock.self, from: stored).open(LAContext()) == key)
    }

    @Test(.enabled(if: BiometricLock.isAvailable)) func aFingerIsAskedByTheChipItself() throws {
        let sealed = try lock(Data("key".utf8), [.privateKeyUsage, .biometryCurrentSet])
        let silent = LAContext()
        silent.interactionNotAllowed = true
        #expect(throws: VaultError.self) { try sealed.open(silent) }
    }

    @Test(.enabled(if: BiometricLock.isAvailable)) func anotherLockDoesNotOpenWithThisChipKey() throws {
        let one = try lock(Data("one".utf8), .privateKeyUsage)
        var two = try lock(Data("two".utf8), .privateKeyUsage)
        two.sealed = one.sealed
        #expect(throws: (any Error).self) { try two.open(LAContext()) }
    }

    @Test func aCancelledQuestionIsToldFromARefusal() {
        #expect(BiometricLock.problem(LAError(.userCancel)) == .keychain(errSecUserCanceled))
        #expect(BiometricLock.problem(LAError(.systemCancel)) == .keychain(errSecUserCanceled))
        #expect(BiometricLock.problem(LAError(.authenticationFailed)) == .keychain(errSecAuthFailed))
        #expect(BiometricLock.problem(LAError(.biometryLockout)) == .keychain(errSecAuthFailed))
    }
    #endif
}
