import Foundation

/// The user's key and the keys of their organisations.
public struct KeyRing: Sendable {
    public let user: SymmetricKeyPair
    private let organizations: [String: SymmetricKeyPair]

    public init(user: SymmetricKeyPair, profile: JSON, privateKey fallback: String? = nil) {
        self.user = user
        var opened: [String: SymmetricKeyPair] = [:]
        if let sealed = profile["privateKey"].text ?? fallback,
           let der = try? EncString(sealed).decrypt(with: user),
           let rsa = try? RSAPrivateKey(pkcs8: der) {
            for organization in profile["organizations"].array {
                guard let id = organization["id"].text, let key = organization["key"].text,
                      let raw = try? EncString(key).decrypt(with: rsa) else { continue }
                opened[id] = try? SymmetricKeyPair(raw)
            }
        }
        organizations = opened
    }

    public func base(organizationID: String?) throws -> SymmetricKeyPair {
        guard let organizationID else { return user }
        guard let key = organizations[organizationID] else { throw VaultError.noKeyForItem }
        return key
    }

    /// An item's own key when it has one, else its owner's.
    public func key(for cipher: JSON) throws -> SymmetricKeyPair {
        let base = try base(organizationID: cipher["organizationId"].text)
        guard let own = cipher["key"].text else { return base }
        return try SymmetricKeyPair(EncString(own).decrypt(with: base))
    }
}

extension SymmetricKeyPair {
    public func seal(_ text: String) throws -> String { try EncString.encrypt(Data(text.utf8), with: self).description }

    public func open(_ sealed: String) -> String? {
        (try? EncString(sealed).decrypt(with: self)).flatMap { String(data: $0, encoding: .utf8) }
    }
}
