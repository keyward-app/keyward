import CryptoKit
import Foundation

/// The two private halves of an account on keyward-server.
struct KeywardKeys: Sendable {
    let agreement: Curve25519.KeyAgreement.PrivateKey
    let signing: Curve25519.Signing.PrivateKey
}

/// Members and invitations by sections 3.6 and 5.9 of the server's `docs/SPEC.md`.
extension KeywardContents: SharingContents {
    private static func access(_ grants: JSON) -> [String: Access] {
        Dictionary(grants.array.compactMap { grant in
            grant["vault_id"].text.flatMap { id in grant["role"].text.flatMap(Access.init(rawValue:)).map { (id, $0) } }
        }) { a, b in a == .write ? a : b }
    }

    private static func grants(_ access: [String: Access]) -> [(id: String, role: String)] {
        access.sorted { $0.key < $1.key }.map { ($0.key, $0.value.rawValue) }
    }

    func sharing(of organizationID: String, _ call: Call) async throws -> Sharing {
        guard case .array(let list) = try await call("GET", ["orgs", organizationID, "members"], nil) else { throw APIError.unreadable }
        var members = try list.map { raw in
            guard let id = raw["user_id"].text, let role = raw["role"].text.flatMap(OrganizationRole.init(rawValue:)), let identity = raw["identity_public_key"].text,
                  let publicKey = raw["public_key"].text, let key = Data(base64Encoded: identity) else { throw APIError.unreadable }
            return Member(id: id, email: raw["email"].text ?? "", role: role, isMe: id == userID,
                          // One's own from the key here: the server must not be able to show both sides the same wrong code.
                          code: KeywardCrypto.fingerprint(id == userID ? keys.signing.publicKey.rawRepresentation : key),
                          access: Self.access(raw["vaults"]), identity: identity, publicKey: publicKey)
        }
        guard let me = members.first(where: \.isMe), me.role != .member else { return Sharing(members: members, invitations: []) }
        for pending in try await call("GET", ["orgs", organizationID, "pending-grants"], nil).array {
            guard let index = members.firstIndex(where: { $0.id == pending["user_id"].text }) else { continue }
            members[index].waiting = Self.access(pending["vault_grants"]).filter { vaults[$0.key] != nil }
        }
        let invitations = try await call("GET", ["orgs", organizationID, "invites"], nil).array.map { raw in
            guard let id = raw["invite_id"].text, let role = raw["org_role"].text.flatMap(OrganizationRole.init(rawValue:)) else { throw APIError.unreadable }
            return OpenInvitation(id: id, role: role, access: Self.access(raw["vault_grants"]), expires: Session.date(raw["expires_at"]))
        }
        return Sharing(members: members, invitations: invitations)
    }

    func invite(to organizationID: String, role: OrganizationRole, access: [String: Access], lifetime: TimeInterval, server: URL, _ call: Call) async throws -> Invitation {
        guard let key = organizationKeys[organizationID] else { throw VaultError.noKeyForItem }
        let token = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }.base64URL
        let hash = KeywardCrypto.tokenHash(token), grants = Self.grants(access), expires = Date.now.addingTimeInterval(lifetime)
        let organizationCode = KeywardCrypto.organizationFingerprint(organizationID, key: key)
        let inviterCode = KeywardCrypto.fingerprint(keys.signing.publicKey.rawRepresentation)
        // The spec fixes the order of the names. The values are ids, hex and dates: nothing to escape.
        let payload = Data("""
        {"org_id":"\(organizationID)","org_fingerprint":"\(organizationCode)","org_role":"\(role.rawValue)",\
        "vault_grants":[\(grants.map { #"{"vault_id":"\#($0.id)","role":"\#($0.role)"}"# }.joined(separator: ","))],\
        "invited_by":"\(userID)","inviter_fingerprint":"\(inviterCode)","token_hash":"\(hash)",\
        "expires_at":"\(expires.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true)))"}
        """.utf8)
        _ = try await call("POST", ["orgs", organizationID, "invites"], [
            "channel": "link", "dest": .null, "org_role": .string(role.rawValue),
            "vault_grants": .array(grants.map { ["vault_id": .string($0.id), "role": .string($0.role)] }),
            "expires_in": .int(Int64(lifetime)), "token_hash": .string(hash),
            "wrapped_org_key": .string(KeywardCrypto.seal(key.withUnsafeBytes { Data($0) }, key: KeywardCrypto.invitationKey(token), aad: Data(hash.utf8))),
            "signed_payload": .string(payload.base64EncodedString()), "payload_sig": .string(keys.signing.signature(for: payload).base64EncodedString()),
        ])
        return Invitation(link: InvitationLink.url(token, server: server), organizationCode: organizationCode, inviterCode: inviterCode, expires: expires)
    }

    var ownCode: String? { KeywardCrypto.fingerprint(keys.signing.publicKey.rawRepresentation) }

    func admit(_ member: Member, in organizationID: String, _ call: Call) async throws {
        for (collection, access) in member.waiting { try await give(access, in: collection, to: member, call) }
    }

    func cancel(invitation id: String, in organizationID: String, _ call: Call) async throws { _ = try await call("DELETE", ["invites", id], nil) }

    func open(invitation token: String, _ call: Call) async throws -> Invited {
        let hash = KeywardCrypto.tokenHash(token), raw: JSON
        do { raw = try await call("GET", ["invites", "by-token", hash], nil) } catch APIError.refused, APIError.status(404) { throw SharingError.spent }
        guard let signed = raw["signed_payload"].text.flatMap({ Data(base64Encoded: $0) }), let signature = raw["payload_sig"].text.flatMap({ Data(base64Encoded: $0) }),
              let identity = raw["inviter_identity_public_key"].text.flatMap({ Data(base64Encoded: $0) }), let wrapped = raw["wrapped_org_key"].text,
              let inviter = try? Curve25519.Signing.PublicKey(rawRepresentation: identity), inviter.isValidSignature(signature, for: signed),
              let payload = try? JSON.exact(signed), let id = payload["org_id"].text, let role = payload["org_role"].text.flatMap(OrganizationRole.init(rawValue:)),
              payload["token_hash"].text == hash, payload["inviter_fingerprint"].text == KeywardCrypto.fingerprint(identity),
              let secret = try? KeywardCrypto.open(wrapped, key: KeywardCrypto.invitationKey(token), aad: Data(hash.utf8)), secret.count == 32,
              case let key = SymmetricKey(data: secret), payload["org_fingerprint"].text == KeywardCrypto.organizationFingerprint(id, key: key),
              let name = name(raw["org_name_enc"].text, key) else { throw SharingError.forged }
        return Invited(organizationID: id, organization: name, role: role, access: Self.access(payload["vault_grants"]),
                       organizationCode: KeywardCrypto.organizationFingerprint(id, key: key), inviterCode: KeywardCrypto.fingerprint(identity), key: key, tokenHash: hash)
    }

    func accept(_ invited: Invited, _ call: Call) async throws {
        _ = try await call("POST", ["invites", "by-token", invited.tokenHash, "accept"], ["wrapped_org_key": .string(KeywardCrypto.seal(invited.key, to: keys.agreement.publicKey))])
    }

    func give(_ access: Access, in collectionID: String, to member: Member, _ call: Call) async throws {
        guard let vault = vaults[collectionID] else { throw VaultError.noKeyForItem }
        _ = try await call("PUT", ["vaults", collectionID, "access", member.id], ["role": .string(access.rawValue), "wrapped_vault_key": .string(seal(vault.key, to: member))])
    }

    private func seal(_ key: SymmetricKey, to member: Member) throws -> String {
        if member.id == userID { return try KeywardCrypto.seal(key, to: keys.agreement.publicKey) }
        guard let identity = Data(base64Encoded: member.identity),
              let publicKey = KeywardCrypto.publicKey(member.publicKey, identity: identity, userID: member.id) else { throw SharingError.changedKeys(member.email) }
        return try KeywardCrypto.seal(key, to: publicKey)
    }

    func takeAccess(in collectionID: String, from memberID: String, _ call: Call) async throws { _ = try await call("DELETE", ["vaults", collectionID, "access", memberID], nil) }

    func setRole(_ role: OrganizationRole, of memberID: String, in organizationID: String, _ call: Call) async throws {
        _ = try await call("PATCH", ["orgs", organizationID, "members", memberID], ["role": .string(role.rawValue)])
    }

    func remove(member id: String, from organizationID: String, _ call: Call) async throws { _ = try await call("DELETE", ["orgs", organizationID, "members", id], nil) }

    func handOver(_ organizationID: String, to memberID: String, _ call: Call) async throws {
        _ = try await call("POST", ["orgs", organizationID, "transfer"], ["to_user_id": .string(memberID)])
    }

    func staleCollection(in organizationID: String) -> String? {
        guard raw["orgs"].array.contains(where: { $0["id"].text == organizationID && ["owner", "admin"].contains($0["role"].text) }) else { return nil }
        return vaults.values.filter { $0.organizationID == organizationID && !$0.readOnly && ($0.needsNewKey || $0.previousKey != nil) }.map(\.id).min()
    }

    /// The first request changes the key and leaves the old one sealed under it at the server; the next ones
    /// carry the contents over, a page at a time. Whoever stops in between can still read everything.
    /// Its key is sealed to this account only: the others are given access one by one.
    func createCollection(_ name: String, in organizationID: String, _ call: Call) async throws {
        let key = SymmetricKey(size: .bits256)
        _ = try await call("POST", ["orgs", organizationID, "vaults"], [
            "vault_id": .string(UUID().uuidString.lowercased()), "name_enc": .string(KeywardCrypto.seal(Data(name.utf8), key: key)),
            "wrapped_vault_key": .string(KeywardCrypto.seal(key, to: keys.agreement.publicKey)),
        ])
    }

    func deleteCollection(_ id: String, in organizationID: String, _ call: Call) async throws { _ = try await call("DELETE", ["vaults", id], nil) }

    func renewKey(of collectionID: String, for members: [Member], _ call: Call) async throws {
        guard let vault = vaults[collectionID], let version = vault.keyVersion.int else { throw VaultError.noKeyForItem }
        let stored = raw["items"].array.filter { $0["vault_id"].text == collectionID && ($0["key_version"].int ?? 0) < version }
        guard let old = vault.previousKey else {
            guard stored.isEmpty else { throw SharingError.damagedItems }
            guard let name = name(vault.sealedName, vault.key) else { throw VaultError.damaged }
            let key = SymmetricKey(size: .bits256)
            _ = try await call("POST", ["vaults", collectionID, "rotate"], [
                "from_key_version": .int(Int64(version)), "name_enc": .string(KeywardCrypto.seal(Data(name.utf8), key: key)),
                "previous_key_enc": .string(KeywardCrypto.seal(vault.key.withUnsafeBytes { Data($0) }, key: key)),
                "members": .array(try members.filter { $0.access[collectionID] != nil }.map { ["user_id": .string($0.id), "wrapped_vault_key": .string(try seal(key, to: $0))] }),
            ])
            return
        }
        let folders: [JSON] = try raw["folders"].array.filter { $0["vault_id"].text == collectionID }.compactMap { folder in
            guard let id = folder["id"].text, name(folder["name_enc"].text, vault.key) == nil, let name = name(folder["name_enc"].text, old) else { return nil }
            return ["folder_id": .string(id), "name_enc": .string(try KeywardCrypto.seal(Data(name.utf8), key: vault.key)), "revision_date": folder["revision_date"]]
        }
        var items: [JSON] = [], size = 0
        for item in stored {
            guard let id = item["id"].text, let type = item["item_type"].text, let sealed = item["data_enc"].text else { throw SharingError.damagedItems }
            if !items.isEmpty, size + sealed.count > 1_000_000 { break }
            let context = KeywardCrypto.itemContext(vault: collectionID, item: id, type: type)
            guard let plain = try? KeywardCrypto.open(sealed, key: old, aad: context) else { throw SharingError.damagedItems }
            items.append(["item_id": .string(id), "data_enc": .string(try KeywardCrypto.seal(plain, key: vault.key, aad: context)), "blind_idx": [], "revision_date": item["revision_date"]])
            size += sealed.count
        }
        _ = try await call("POST", ["vaults", collectionID, "rotate", "items"], ["key_version": vault.keyVersion, "items": .array(items), "folders": .array(folders)])
    }
}

extension KeywardCrypto {
    private static func hex(_ bytes: some Sequence<UInt8>) -> String { bytes.map { String(format: "%02x", $0) }.joined() }

    static func tokenHash(_ token: String) -> String { hex(SHA256.hash(data: Data(token.utf8))) }

    static func invitationKey(_ token: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(token.utf8)), info: Data("keyward:invite:v1".utf8), outputByteCount: 32)
    }

    /// Of a person's identity key.
    static func fingerprint(_ identity: Data) -> String { hex(SHA256.hash(data: identity).prefix(8)) }

    static func organizationFingerprint(_ id: String, key: SymmetricKey) -> String {
        hex(SHA256.hash(data: Data(("keyward:orgfp:v1" + id).utf8) + key.withUnsafeBytes { Data($0) }).prefix(16))
    }

    /// `version || X25519 key || signature`: nil unless the identity signed this key for this person.
    static func publicKey(_ envelope: String, identity: Data, userID: String) -> Curve25519.KeyAgreement.PublicKey? {
        guard let data = Data(base64Encoded: envelope), data.count == 97, data.first == 1, let signer = try? Curve25519.Signing.PublicKey(rawRepresentation: identity) else { return nil }
        let key = Data(data[1..<33])
        guard signer.isValidSignature(Data(data[33...]), for: Data(("keyward:pubkey:v1" + userID).utf8) + key) else { return nil }
        return try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: key)
    }
}
