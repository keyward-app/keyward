public enum VaultError: Error, Equatable {
    case locked
    case noKeyForItem
    case notFound
    case nameEmpty
    case passkeyNeedsLogin
    case wrongPIN(left: Int)
    case pinWiped
    case keychain(Int32)
    /// The Secure Enclave is there and did not make a key: for a moment, or never on this device. Nothing weaker is done instead unasked.
    case chipRefused
    case damaged
    /// The server keeps an account that is the only owner of a shared organization.
    case onlyOwner
}
