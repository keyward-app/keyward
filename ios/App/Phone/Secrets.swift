import SwiftUI

/// Confirming every show and copy is a setting of the Mac: Mac/Security/SecretGate.swift has the same names.
extension AppModel {
    var coversSecrets: Bool { false }
    func secret(strict _: Bool = false, _ work: @escaping () -> Void) { work() }
    func takeSecretRule() async {}
    func withoutAsking(_ work: () -> Void) { work() }
}
