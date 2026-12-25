public enum VaultError: Error, Equatable {
    case locked
    case noKeyForItem
    case notFound
    case nameEmpty
    case passkeyNeedsLogin
    case wrongPIN(left: Int)
    case pinWiped
    case keychain(Int32)
    case damaged
    /// The server keeps an account that is the only owner of a shared organization.
    case onlyOwner
}
