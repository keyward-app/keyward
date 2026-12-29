import CryptoKit
import Foundation

/// Members as Bitwarden and Vaultwarden keep them: invited by email, let in by an administrator who seals the organization's key to them.
extension BitwardenContents: SharingContents {
    private static let owner: Int64 = 0, admin: Int64 = 1, user: Int64 = 2

    var ownCode: String? {
        guard let id = raw["profile"]["id"].text, let key = try? ring.privateKey?.publicKey() else { return nil }
        return try? Fingerprint.phrase(userID: id, publicKey: key)
    }

    private func role(_ raw: JSON) -> OrganizationRole {
        switch raw["type"].int.map(Int64.init) {
        case Self.owner: .owner
        case Self.admin: .admin
        // A custom role manages at most a part.
        default: .member
        }
    }

    private static func type(_ role: OrganizationRole) -> Int64 { role == .owner ? owner : role == .admin ? admin : user }

    private func access(_ member: JSON, in organizationID: String) -> [String: Access] {
        if role(member) != .member {
            return Dictionary(uniqueKeysWithValues: snapshot.collections.filter { $0.organizationID == organizationID }.map { ($0.id, .write) })
        }
        return Dictionary(member["collections"].array.compactMap { c in c["id"].text.map { ($0, c["readOnly"].flag ? .read : .write) } }) { a, _ in a }
    }

    func sharing(of organizationID: String, _ call: Call) async throws -> Sharing {
        guard let mine = raw["profile"]["organizations"].array.first(where: { $0["id"].text == organizationID }) else { throw VaultError.notFound }
        let myID = raw["profile"]["id"].text
        guard role(mine) != .member else {
            // The list of members is for those who manage them.
            let me = Member(id: mine["organizationUserId"].text ?? "", email: raw["profile"]["email"].text ?? "", role: .member, isMe: true, code: ownCode ?? "", access: [:], identity: "", publicKey: "")
            return Sharing(members: [me], invitations: [])
        }
        var members: [Member] = [], invitations: [OpenInvitation] = []
        for raw in try await list(organizationID, call) {
            guard let id = raw["id"].text, let status = raw["status"].int else { throw APIError.unreadable }
            let email = raw["email"].text ?? "", access = access(raw, in: organizationID), isMe = raw["userId"].text == myID
            if status == 0 {
                invitations.append(OpenInvitation(id: id, role: role(raw), access: access, expires: nil, email: email))
                continue
            }
            var member = Member(id: id, email: email, role: role(raw), isMe: isMe, code: isMe ? ownCode ?? "" : "", access: access, identity: "", publicKey: "")
            member.isSuspended = status < 0
            if status == 1, let userID = raw["userId"].text {
                // Only here does a key matter: the organization's own is about to be sealed to it.
                guard let key = try await call("GET", ["users", userID, "public-key"], nil)["publicKey"].text, let der = Data(base64Encoded: key) else { throw APIError.unreadable }
                member = Member(id: id, email: email, role: role(raw), isMe: false, code: try Fingerprint.phrase(userID: userID, publicKey: der), access: access, identity: key, publicKey: key)
                member.waiting = access
                member.isUnconfirmed = true
            }
            members.append(member)
        }
        return Sharing(members: members, invitations: invitations)
    }

    private func list(_ organizationID: String, _ call: Call) async throws -> [JSON] {
        guard case .array(let list) = try await call("GET", ["organizations", organizationID, "users"], ["includeCollections": "true", "includeGroups": "true"])["data"] else { throw APIError.unreadable }
        return list
    }

    func invite(email: String, to organizationID: String, role: OrganizationRole, access: [String: Access], _ call: Call) async throws {
        _ = try await call("POST", ["organizations", organizationID, "users", "invite"], [
            "emails": [.string(email)], "type": .int(Self.type(role)), "groups": [], "permissions": [:], "accessSecretsManager": false,
            "collections": .array(role == .member ? access.sorted { $0.key < $1.key }.map { Self.grant($0.key, $0.value) } : []),
        ])
    }

    private static func grant(_ id: String, _ access: Access) -> JSON {
        ["id": .string(id), "readOnly": .bool(access == .read), "hidePasswords": false, "manage": false]
    }

    func cancel(invitation id: String, in organizationID: String, _ call: Call) async throws { try await expel(id, from: organizationID, call) }

    private func expel(_ id: String, from organizationID: String, _ call: Call) async throws { _ = try await call("DELETE", ["organizations", organizationID, "users", id], nil) }

    func admit(_ member: Member, in organizationID: String, _ call: Call) async throws {
        guard let der = Data(base64Encoded: member.publicKey) else { throw APIError.unreadable }
        let sealed = try EncString.encrypt(ring.base(organizationID: organizationID).rawData(), to: RSAPublicKey(spki: der))
        _ = try await call("POST", ["organizations", organizationID, "users", member.id, "confirm"], ["key": .string(sealed.description)])
    }

    func give(_ access: Access, in collectionID: String, to member: Member, _ call: Call) async throws { try await change(member.id, in: collectionID, to: access, call) }
    func takeAccess(in collectionID: String, from memberID: String, _ call: Call) async throws { try await change(memberID, in: collectionID, to: nil, call) }

    private func change(_ memberID: String, in collectionID: String, to access: Access?, _ call: Call) async throws {
        guard let organizationID = snapshot.collections.first(where: { $0.id == collectionID })?.organizationID else { throw VaultError.notFound }
        try await edit(memberID, in: organizationID, call) { member in
            var all = member["collections"].array
            let at = all.firstIndex { $0["id"].text == collectionID }
            switch (at, access) {
            case (let at?, let access?): all[at]["readOnly"] = .bool(access == .read); if access == .read { all[at]["manage"] = false }
            case (let at?, nil): all.remove(at: at)
            case (nil, let access?): all.append(Self.grant(collectionID, access))
            case (nil, nil): break
            }
            member["collections"] = .array(all)
        }
    }

    /// The server replaces everything about a member at once, so what is not changed is sent back as it came.
    private func edit(_ memberID: String, in organizationID: String, _ call: Call, _ change: (inout JSON) -> Void) async throws {
        guard var member = try await list(organizationID, call).first(where: { $0["id"].text == memberID }) else { throw VaultError.notFound }
        change(&member)
        _ = try await call("PUT", ["organizations", organizationID, "users", memberID], [
            "type": member["type"], "collections": member["collections"], "groups": member["groups"],
            "permissions": member["permissions"].isObject ? member["permissions"] : [:], "accessSecretsManager": false,
        ])
    }

    func setRole(_ role: OrganizationRole, of memberID: String, in organizationID: String, _ call: Call) async throws {
        try await edit(memberID, in: organizationID, call) { $0["type"] = .int(Self.type(role)); $0["permissions"] = .null }
    }

    func remove(member id: String, from organizationID: String, _ call: Call) async throws {
        let mine = raw["profile"]["organizations"].array.first { $0["id"].text == organizationID }
        if mine?["organizationUserId"].text == id { _ = try await call("POST", ["organizations", organizationID, "leave"], nil) } else { try await expel(id, from: organizationID, call) }
    }

    func createCollection(_ name: String, in organizationID: String, _ call: Call) async throws {
        let mine = raw["profile"]["organizations"].array.first { $0["id"].text == organizationID }
        // Newer servers refuse a collection that nobody manages.
        let users: [JSON] = mine?["organizationUserId"].text.map { [["id": .string($0), "readOnly": false, "hidePasswords": false, "manage": true]] } ?? []
        _ = try await call("POST", ["organizations", organizationID, "collections"],
                           ["name": .string(ring.base(organizationID: organizationID).seal(name)), "groups": [], "users": .array(users)])
    }

    /// The server replaces everyone's access with what comes along, so what is there goes back as it came.
    func renameCollection(_ id: String, to name: String, in organizationID: String, _ call: Call) async throws {
        let path = ["organizations", organizationID, "collections", id], now = try await call("GET", path + ["details"], nil)
        guard case .array = now["users"], case .array = now["groups"] else { throw APIError.unreadable }
        _ = try await call("PUT", path, ["name": .string(ring.base(organizationID: organizationID).seal(name)), "externalId": now["externalId"],
                                         "groups": now["groups"], "users": now["users"]])
    }

    func deleteCollection(_ id: String, in organizationID: String, _ call: Call) async throws {
        _ = try await call("DELETE", ["organizations", organizationID, "collections", id], nil)
    }

    /// The organization has one key, and these servers have no way to change it.
    func staleCollection(in organizationID: String) -> String? { nil }
}

/// The five words Bitwarden shows in the settings of an account. The same as `crates/vault/src/fingerprint.rs`.
enum Fingerprint {
    static func phrase(userID: String, publicKey: Data) throws -> String {
        let words = Generator.words
        precondition(words.count == 7776, "the word list is damaged")
        var number = HKDF<SHA256>.expand(pseudoRandomKey: Data(SHA256.hash(data: publicKey)), info: Data(userID.utf8), outputByteCount: 32).withUnsafeBytes { [UInt8]($0) }
        return (0..<5).map { _ in
            var rest = 0
            for i in number.indices { let current = rest << 8 | Int(number[i]); number[i] = UInt8(current / words.count); rest = current % words.count }
            return words[rest]
        }.joined(separator: "-")
    }
}
