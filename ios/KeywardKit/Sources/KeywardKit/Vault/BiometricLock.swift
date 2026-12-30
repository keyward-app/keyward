#if os(macOS)
import CryptoKit
import Foundation
import LocalAuthentication
import os
import Security

/// The user key as the Mac keeps it for Touch ID.
///
/// The keychain that itself asks for a finger, the one iOS has, opens on a Mac only to an app with a provisioning
/// profile. The older keychain knows no fingers. So the finger is asked by the Secure Enclave: a key that never
/// leaves the chip and works only for the fingers enrolled now has to take part in every opening. What lies in the
/// keychain is useless without it, to another program and on another Mac.
///
/// An older Mac may have a sensor and no such chip for us. There the keychain alone keeps the key, to this app, and
/// the app asks for the finger before it takes it: weaker, and said so wherever it is turned on. The same where the chip is
/// there and makes no key, but then only if the person chooses it.
struct BiometricLock: Codable, Sendable {
    /// The chip's own sealed form of its key. Nil where there is no chip.
    private let chip: Data?
    /// The public half of the key made for this one sealing.
    private let point: Data
    var sealed: Data
    /// What the system says of the enrolled fingers. The chip refuses other ones by itself; this only tells why.
    let state: Data?

    static var isAvailable: Bool { SecureEnclave.isAvailable }

    init(_ data: Data, chipless: Bool = false) throws {
        let context = LAContext()
        guard Self.isAvailable, !chipless else { try self.init(withoutChip: data, state: Self.fingers(context)); return }
        try self.init(data, accessible: kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, flags: [.privateKeyUsage, .biometryCurrentSet], state: Self.fingers(context))
    }

    init(_ data: Data, accessible: CFString, flags: SecAccessControlCreateFlags, state: Data?,
         make: (SecAccessControl) throws -> SecureEnclave.P256.KeyAgreement.PrivateKey = { try .init(accessControl: $0) }) throws {
        guard Self.isAvailable, let access = SecAccessControlCreateWithFlags(nil, accessible, flags, nil) else { throw VaultError.keychain(errSecUnimplemented) }
        guard let key = try? make(access) else { throw VaultError.chipRefused }
        do {
            // Only the public half of the chip's key is needed to seal: turning Touch ID on asks for no second touch.
            let once = P256.KeyAgreement.PrivateKey()
            chip = key.dataRepresentation
            point = once.publicKey.rawRepresentation
            sealed = try ChaChaPoly.seal(data, using: Self.key(once.sharedSecretFromKeyAgreement(with: key.publicKey), point)).combined
        } catch { throw Self.problem(error) }
        self.state = state
    }

    init(withoutChip data: Data, state: Data?) throws {
        // Without them it could not be told that other fingers were enrolled.
        guard let state else { throw VaultError.keychain(errSecUnimplemented) }
        (chip, point, sealed, self.state) = (nil, Data(), data, state)
    }

    /// Blocks until the finger is given or refused.
    func open(_ context: LAContext) throws -> Data {
        guard let chip else {
            try Self.askFinger(context, state)
            return sealed
        }
        do {
            let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: chip, authenticationContext: context)
            let secret = try key.sharedSecretFromKeyAgreement(with: P256.KeyAgreement.PublicKey(rawRepresentation: point))
            return try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: sealed), using: Self.key(secret, point))
        } catch { throw Self.problem(error) }
    }

    /// What the chip does by itself where there is one: only the fingers of before count.
    private static func askFinger(_ context: LAContext, _ state: Data?) throws {
        guard let state, state == fingers(context) else { throw VaultError.keychain(errSecAuthFailed) }
        let answer = OSAllocatedUnfairLock<Result<Void, any Error>>(initialState: .failure(VaultError.keychain(errSecAuthFailed))), done = DispatchSemaphore(value: 0)
        context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: context.localizedReason) { given, error in
            answer.withLock { $0 = given ? .success(()) : .failure(error ?? VaultError.keychain(errSecAuthFailed)) }
            done.signal()
        }
        done.wait()
        do { try answer.withLock { try $0.get() } } catch { throw problem(error) }
    }

    /// Other fingers were enrolled since: this lock never opens again.
    func isStale(_ context: LAContext) -> Bool {
        guard let state, let now = Self.fingers(context) else { return false }
        return state != now
    }

    private static func fingers(_ context: LAContext) -> Data? {
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else { return nil }
        return context.domainState.biometry.stateHash
    }

    private static func key(_ secret: SharedSecret, _ point: Data) -> CryptoKit.SymmetricKey {
        secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: point, sharedInfo: Data("keyward:biometric".utf8), outputByteCount: 32)
    }

    /// In the words of the keychain, which the screens already know.
    static func problem(_ error: any Error) -> VaultError {
        if let known = error as? VaultError { return known }
        let error = error as NSError
        guard error.domain == LAError.errorDomain else { return .keychain(error.domain == NSOSStatusErrorDomain ? Int32(error.code) : errSecAuthFailed) }
        return switch LAError.Code(rawValue: error.code) {
        case .userCancel, .systemCancel, .appCancel: .keychain(errSecUserCanceled)
        case .notInteractive: .keychain(errSecInteractionNotAllowed)
        default: .keychain(errSecAuthFailed)
        }
    }
}
#endif
