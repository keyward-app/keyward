import CryptoKit
import Foundation
import LocalAuthentication
import Security
import Testing
@testable import KeywardKit

/// `KW_REAL_KEYCHAIN=1 swift test --filter KeychainTests`: on a Mac the real one is the person's login keychain, and
/// Touch ID is asked of the system. Neither is for a run of the tests that did not ask for it.
private let real = ProcessInfo.processInfo.environment["KW_REAL_KEYCHAIN"] != nil

@Suite struct KeychainTests {
    @Test(.enabled(if: real)) func theRealOneKeepsReplacesAndForgets() throws {
        let keychain = Keychain(service: "test.keyward.\(UUID().uuidString)", accessGroup: nil)
        defer { try? keychain.remove("pin") }
        #expect(try keychain.get("pin") == nil)
        try keychain.set(Data([1]), for: "pin")
        try keychain.set(Data([2]), for: "pin")
        #expect(try keychain.get("pin") == Data([2]))
        try keychain.remove("pin")
        #expect(try keychain.get("pin") == nil)
    }

    /// No other test may make one: a vault of the tests lives in a keychain in memory.
    @Test func noOtherTestReachesTheRealOne() throws {
        let tests = URL(filePath: #filePath).resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
        let files = try #require(FileManager.default.enumerator(at: tests, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" && $0.lastPathComponent != "KeychainTests.swift" }
        #expect(files.count > 10)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for call in ["Keychain(service", "Keychain.init(", "SecItem", "SecKeychain"] {
                #expect(!text.contains(call), "\(file.lastPathComponent): \(call)")
            }
        }
    }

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

    @Test(.enabled(if: real && BiometricLock.isAvailable)) func theChipOpensWhatItSealed() throws {
        let key = Data((0..<64).map { UInt8($0) })
        let stored = try JSONEncoder().encode(lock(key, .privateKeyUsage))
        #expect(!stored.contains(key))
        #expect(try JSONDecoder().decode(BiometricLock.self, from: stored).open(LAContext()) == key)
    }

    @Test(.enabled(if: real && BiometricLock.isAvailable)) func aFingerIsAskedByTheChipItself() throws {
        let sealed = try lock(Data("key".utf8), [.privateKeyUsage, .biometryCurrentSet])
        let silent = LAContext()
        silent.interactionNotAllowed = true
        #expect(throws: VaultError.self) { try sealed.open(silent) }
    }

    @Test(.enabled(if: real && BiometricLock.isAvailable)) func anotherLockDoesNotOpenWithThisChipKey() throws {
        let one = try lock(Data("one".utf8), .privateKeyUsage)
        var two = try lock(Data("two".utf8), .privateKeyUsage)
        two.sealed = one.sealed
        #expect(throws: (any Error).self) { try two.open(LAContext()) }
    }

    @Test func withoutAChipTheKeyIsNotGivenWithoutTheFinger() throws {
        #expect(throws: VaultError.self) { try BiometricLock(withoutChip: Data("key".utf8), state: nil) }
        let made = try JSONEncoder().encode(BiometricLock(withoutChip: Data("key".utf8), state: Data("other fingers".utf8)))
        let lock = try JSONDecoder().decode(BiometricLock.self, from: made), silent = LAContext()
        silent.interactionNotAllowed = true
        #expect(throws: VaultError.self) { try lock.open(silent) }
    }

    @Test(.enabled(if: BiometricLock.isAvailable)) func aChipThatMakesNoKeyIsToldAndNotGoneRound() {
        #expect(throws: VaultError.chipRefused) {
            try BiometricLock(Data("key".utf8), accessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, flags: .privateKeyUsage, state: Data("fingers".utf8)) { _ in throw CryptoKitError.underlyingCoreCryptoError(error: -1) }
        }
    }

    @Test func aCancelledQuestionIsToldFromARefusal() {
        #expect(BiometricLock.problem(LAError(.userCancel)) == .keychain(errSecUserCanceled))
        #expect(BiometricLock.problem(LAError(.systemCancel)) == .keychain(errSecUserCanceled))
        #expect(BiometricLock.problem(LAError(.authenticationFailed)) == .keychain(errSecAuthFailed))
        #expect(BiometricLock.problem(LAError(.biometryLockout)) == .keychain(errSecAuthFailed))
    }
    #endif
}
