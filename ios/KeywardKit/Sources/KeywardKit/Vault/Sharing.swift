import CryptoKit
import Foundation

public enum OrganizationRole: String, Sendable, CaseIterable { case owner, admin, member }

/// What a member may do in a collection.
public enum Access: String, Sendable, CaseIterable { case read, write }

/// Someone in an organization.
public struct Member: Identifiable, Hashable, Sendable {
    public let id: String
    public let email: String
    public let role: OrganizationRole
    public let isMe: Bool
    /// Compared by voice or in person: a server that swaps the member's keys cannot keep it.
    public let code: String
    /// By collection. Empty unless this account manages the organization.
    public var access: [String: Access]
    /// Promised by the invitation and not given yet: only a person can hand the key over.
    public var waiting: [String: Access] = [:]
    /// The identity is not the one this device saw before.
    public var isChanged = false
    /// Accepted the invitation and has no key of the organization yet.
    var isUnconfirmed = false
    public var isSuspended = false
    public var isWaiting: Bool { isUnconfirmed || !waiting.isEmpty }

    let identity: String
    let publicKey: String
}

/// How a server lets people in.
public enum InvitationKind: Sendable { case link, email }

/// What nobody answered yet.
public struct OpenInvitation: Identifiable, Hashable, Sendable {
    public let id: String
    public let role: OrganizationRole
    public let access: [String: Access]
    public let expires: Date?
    /// Whom it was sent to. A link is for anyone.
    public var email: String?
}

/// Who is in an organization, as the server tells it now.
public struct Sharing: Sendable {
    public internal(set) var members: [Member]
    public let invitations: [OpenInvitation]
    public var me: Member? { members.first(where: \.isMe) }
}

/// Made here and shown once: the server never learns the link.
public struct Invitation: Sendable {
    public let link: URL
    public let organizationCode: String
    public let inviterCode: String
    public let expires: Date
}

/// What a link leads to, after its signature and keys were checked.
public struct Invited: Sendable {
    public let organizationID: String
    public let organization: String
    public let role: OrganizationRole
    public let access: [String: Access]
    public let organizationCode: String
    public let inviterCode: String

    let key: SymmetricKey
    let tokenHash: String
}

public enum SharingError: Error, Equatable {
    case notAnInvitation
    /// The link leads to another server than the account's.
    case otherServer(String)
    /// Used, cancelled or out of date.
    case spent
    /// Its signature or its keys do not hold.
    case forged
    case alreadyIn
    /// The member's keys are not the ones seen before: nothing is given to them.
    case changedKeys(String)
    /// Some items do not open with the old key, so the new one cannot take over.
    case damagedItems
}

/// Sharing as one server does it.
protocol SharingContents: VaultContents {
    /// What this account shows others to compare.
    var ownCode: String? { get }
    func sharing(of organizationID: String, _ call: Call) async throws -> Sharing
    func invite(to organizationID: String, role: OrganizationRole, access: [String: Access], lifetime: TimeInterval, server: URL, _ call: Call) async throws -> Invitation
    func invite(email: String, to organizationID: String, role: OrganizationRole, access: [String: Access], _ call: Call) async throws
    func cancel(invitation id: String, in organizationID: String, _ call: Call) async throws
    func open(invitation token: String, _ call: Call) async throws -> Invited
    func accept(_ invited: Invited, _ call: Call) async throws
    /// Everything the invitation promised.
    func admit(_ member: Member, in organizationID: String, _ call: Call) async throws
    func give(_ access: Access, in collectionID: String, to member: Member, _ call: Call) async throws
    func takeAccess(in collectionID: String, from memberID: String, _ call: Call) async throws
    func setRole(_ role: OrganizationRole, of memberID: String, in organizationID: String, _ call: Call) async throws
    func remove(member id: String, from organizationID: String, _ call: Call) async throws
    func handOver(_ organizationID: String, to memberID: String, _ call: Call) async throws
    func createCollection(_ name: String, in organizationID: String, _ call: Call) async throws
    func renameCollection(_ id: String, to name: String, in organizationID: String, _ call: Call) async throws
    /// On keyward's own server its items go with it; on the others they stay in the organization.
    func deleteCollection(_ id: String, in organizationID: String, _ call: Call) async throws
    /// A collection whose key someone without access may still know, and this account can change.
    func staleCollection(in organizationID: String) -> String?
    /// One request towards a new key. Safe to stop after any of them.
    func renewKey(of collectionID: String, for members: [Member], _ call: Call) async throws
}

/// What only one kind of server has. The screens ask `Vault.invitations` first.
extension SharingContents {
    func invite(to organizationID: String, role: OrganizationRole, access: [String: Access], lifetime: TimeInterval, server: URL, _ call: Call) async throws -> Invitation { throw VaultError.notFound }
    func invite(email: String, to organizationID: String, role: OrganizationRole, access: [String: Access], _ call: Call) async throws { throw VaultError.notFound }
    func open(invitation token: String, _ call: Call) async throws -> Invited { throw VaultError.notFound }
    func accept(_ invited: Invited, _ call: Call) async throws { throw VaultError.notFound }
    func handOver(_ organizationID: String, to memberID: String, _ call: Call) async throws { throw VaultError.notFound }
    func renewKey(of collectionID: String, for members: [Member], _ call: Call) async throws { throw VaultError.notFound }
    func renameCollection(_ id: String, to name: String, in organizationID: String, _ call: Call) async throws { throw VaultError.notFound }
}

extension Vault {
    public nonisolated var invitations: InvitationKind { backend is KeywardBackend ? .link : .email }

    public func ownCode() throws -> String? { (try opened() as? any SharingContents)?.ownCode }

    private func shared<T: Sendable>(_ work: @escaping (any SharingContents, Call) async throws -> T) async throws -> T {
        try await write { contents, call in
            guard let contents = contents as? any SharingContents else { throw VaultError.notFound }
            return try await work(contents, call)
        }
    }

    private func asked<T: Sendable>(_ work: @escaping (any SharingContents, Call) async throws -> T) async throws -> T {
        guard let contents = try opened() as? any SharingContents else { throw VaultError.notFound }
        return try await work(contents) { method, path, body in try await self.authorized { try await $0.call(method, path, body, token: $1) } }
    }

    public func sharing(of organizationID: String) async throws -> Sharing {
        try noted(try await asked { try await $0.sharing(of: organizationID, $1) })
    }

    /// Every identity is remembered when first seen; one that differs later is marked.
    private func noted(_ sharing: Sharing) throws -> Sharing {
        var sharing = sharing, seen = try storage.identities()
        let before = seen
        for (index, member) in sharing.members.enumerated() where !member.identity.isEmpty {
            if let known = seen[member.id] { sharing.members[index].isChanged = known != member.identity } else { seen[member.id] = member.identity }
        }
        if seen != before { try storage.saveIdentities(seen) }
        return sharing
    }

    public func invite(to organizationID: String, role: OrganizationRole, access: [String: Access], lifetime: TimeInterval) async throws -> Invitation {
        let server = account.server.base
        return try await asked { try await $0.invite(to: organizationID, role: role, access: access, lifetime: lifetime, server: server, $1) }
    }

    public func invite(email: String, to organizationID: String, role: OrganizationRole, access: [String: Access]) async throws {
        try await asked { try await $0.invite(email: email, to: organizationID, role: role, access: access, $1) }
    }

    public func cancel(invitation id: String, in organizationID: String) async throws { try await asked { try await $0.cancel(invitation: id, in: organizationID, $1) } }

    /// `text`: the link, or what a QR code held.
    public func open(invitation text: String) async throws -> Invited {
        let token = try InvitationLink.token(text, server: account.server.base)
        let invited = try await asked { try await $0.open(invitation: token, $1) }
        guard try !snapshot().organizations.contains(where: { $0.id == invited.organizationID }) else { throw SharingError.alreadyIn }
        return invited
    }

    public func accept(_ invited: Invited) async throws { try await shared { try await $0.accept(invited, $1) } }

    /// `nil` takes the access away, and the collection gets a new key.
    public func setAccess(_ access: Access?, in collectionID: String, of member: Member, organizationID: String) async throws {
        if let access {
            try trusted(member)
            try await shared { try await $0.give(access, in: collectionID, to: member, $1) }
        } else {
            try await shared { try await $0.takeAccess(in: collectionID, from: member.id, $1) }
            try await renewKeys(in: organizationID)
        }
    }

    /// Everything the invitation promised, after the codes were compared.
    public func admit(_ member: Member, in organizationID: String) async throws {
        try trusted(member)
        try await shared { try await $0.admit(member, in: organizationID, $1) }
    }

    public func setRole(_ role: OrganizationRole, of member: Member, in organizationID: String) async throws {
        try await shared { try await $0.setRole(role, of: member.id, in: organizationID, $1) }
    }

    /// The one removed may have kept the keys, so the collections get new ones.
    public func remove(_ member: Member, from organizationID: String) async throws {
        try await shared { try await $0.remove(member: member.id, from: organizationID, $1) }
        if !member.isMe { try await renewKeys(in: organizationID) }
    }

    public func handOver(_ organizationID: String, to member: Member) async throws {
        try trusted(member)
        try await shared { try await $0.handOver(organizationID, to: member.id, $1) }
    }

    public func createCollection(_ name: String, in organizationID: String) async throws { try await shared { try await $0.createCollection(name, in: organizationID, $1) } }
    public func renameCollection(_ id: String, to name: String, in organizationID: String) async throws { try await shared { try await $0.renameCollection(id, to: name, in: organizationID, $1) } }
    public func deleteCollection(_ id: String, in organizationID: String) async throws { try await shared { try await $0.deleteCollection(id, in: organizationID, $1) } }

    public func needsNewKeys(in organizationID: String) throws -> Bool {
        (try opened() as? any SharingContents)?.staleCollection(in: organizationID) != nil
    }

    /// Goes on from where an earlier try stopped.
    public func renewKeys(in organizationID: String) async throws {
        while true {
            if isBehind { try await sync() }
            guard let contents = try opened() as? any SharingContents, let collection = contents.staleCollection(in: organizationID) else { return }
            let members = try await sharing(of: organizationID).members
            for member in members where member.access[collection] != nil { try trusted(member) }
            try await shared { try await $0.renewKey(of: collection, for: members, $1) }
        }
    }

    private func trusted(_ member: Member) throws {
        guard !member.isChanged else { throw SharingError.changedKeys(member.email) }
    }
}

enum InvitationLink {
    /// The token stays behind the `#`, which no browser sends to a server.
    static func url(_ token: String, server: URL) -> URL { URL(string: server.absoluteString.trimmingSuffix("/") + "/#invite=" + token)! }

    static func token(_ text: String, server: URL) throws -> String {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)), let fragment = url.fragment, fragment.hasPrefix("invite="),
              case let token = String(fragment.dropFirst(7)), token.count >= 40, let host = url.host() else { throw SharingError.notAnInvitation }
        guard host == server.host(), url.port == server.port else { throw SharingError.otherServer(host) }
        return token
    }
}

private extension String {
    func trimmingSuffix(_ suffix: String) -> String { hasSuffix(suffix) ? String(dropLast(suffix.count)) : self }
}
