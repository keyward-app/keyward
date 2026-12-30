import LocalAuthentication

/// `LAContext.domainState` of macOS 15 for the build for macOS 13, which has one hash for all of it.
extension LAContext {
    struct Domains {
        struct Domain { let stateHash: Data? }
        let biometry: Domain
    }

    /// Asks the sensor itself: without a question before it the older system says nil.
    var domainState: Domains {
        _ = canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        return Domains(biometry: .init(stateHash: evaluatedPolicyDomainState))
    }
}
