import Foundation

/// Bitwarden's cloud, its self-hosted server and Vaultwarden.
struct BitwardenBackend: Backend {
    let api: BitwardenAPI

    init(server: Server, deviceID: String) { api = BitwardenAPI(server: server, deviceID: deviceID) }

    func signIn(email: String, password: String, second: SecondFactor?, newDeviceCode: String?, known: Account?) async throws -> SignInStep {
        let kdf = try await api.prelogin(email: email).checked(against: known?.kdf)
        let master = try MasterKey.derive(password: password, email: email, kdf: kdf)
        switch try await api.login(email: email, passwordHash: master.passwordHash(password), second: second, newDeviceCode: newDeviceCode) {
        case .twoFactor(let providers, let answers):
            return .twoFactor(providers: providers, pages: TwoFactorPages(vault: api.server.base, answers: answers))
        case .newDevice: return .newDevice
        case .done(let tokens, let protectedKey, let privateKey, let remember):
            let key = try SymmetricKeyPair(EncString(protectedKey).decrypt(with: master.stretch()))
            let sync = try await api.sync(token: tokens.access)
            guard let id = sync["profile"]["id"].text else { throw APIError.unreadable }
            let account = Account(id: id, email: email, server: api.server, kdf: kdf, protectedKey: protectedKey, privateKey: privateKey)
            return .done(Entry(account: account, tokens: tokens, remember: remember, key: key, sync: sync))
        }
    }

    func sendTwoFactorEmail(email: String, password: String) async throws {
        let master = try MasterKey.derive(password: password, email: email, kdf: try await api.prelogin(email: email))
        try await api.sendTwoFactorEmail(email: email, passwordHash: master.passwordHash(password))
    }

    func refresh(_ tokens: Tokens) async throws -> Tokens { try await api.refresh(tokens) }
    func sync(token: String) async throws -> JSON { try await api.sync(token: token) }
    func revision(token: String) async throws -> JSON { try await api.call("GET", ["accounts", "revision-date"], token: token) }

    /// No addresses and no way to end one session: Bitwarden's API has neither.
    func sessions(token: String) async throws -> [Session] {
        try await api.call("GET", ["devices"], token: token)["data"].array.compactMap { d in
            guard let id = d["id"].text else { return nil }
            return Session(id: id, name: d["name"].text, family: .init(bitwarden: d["type"].int ?? -1), isCurrent: d["identifier"].text == api.deviceID,
                           began: Session.date(d["creationDate"]), seen: Session.date(d["revisionDate"]))
        }
    }

    /// What a GET is given goes into the query.
    func call(_ method: String, _ path: [String], _ body: JSON?, token: String) async throws -> JSON {
        if method == "GET", case .object(let fields) = body {
            return try await api.call(method, path, query: fields.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value.text) }, token: token)
        }
        return try await api.call(method, path, json: body, token: token)
    }

    /// Public and without a token, so it may follow the redirect a server is set up to answer with.
    func icon(domain: String, token: String) async throws -> Data? {
        let url = api.server.icons.appending(path: domain).appending(path: "icon.png")
        let (data, answer) = try await Self.icons.data(from: url)
        return (answer as? HTTPURLResponse)?.statusCode == 200 ? data : nil
    }

    private static let icons = URLSession(configuration: .ephemeral)

    func banks(prefix: String, token: String) async throws -> JSON { .null }
    func bankIcon(_ id: String, token: String) async throws -> Data? { nil }

    func key(password: String, account: Account) throws -> SymmetricKeyPair {
        let master = try MasterKey.derive(password: password, email: account.email, kdf: account.kdf)
        do { return try SymmetricKeyPair(EncString(account.protectedKey).decrypt(with: master.stretch())) }
        catch CryptoError.macMismatch { throw APIError.badPassword }
    }

    func cacheKey(_ key: SymmetricKeyPair) -> SymmetricKeyPair { key }

    func open(_ sync: JSON, key: SymmetricKeyPair, account: Account) -> any VaultContents {
        BitwardenContents(raw: sync, ring: KeyRing(user: key, profile: sync["profile"], privateKey: account.privateKey))
    }
}

struct BitwardenContents: VaultContents {
    let raw: JSON
    let ring: KeyRing

    var snapshot: Snapshot {
        let ciphers = raw["ciphers"].array
        let items = ciphers.compactMap { Item(raw: $0, ring: ring) }
        let own = Dictionary(raw["profile"]["organizations"].array.compactMap { v in v["id"].text.map { ($0, v) } }) { a, _ in a }
        /// As in `crates/core/src/items.rs`: the owner and administrators, and a role of its own with this very permission.
        func may(_ permission: String, in id: String?) -> Bool {
            guard let organization = id.flatMap({ own[$0] }) else { return false }
            return [0, 1].contains(organization["type"].int) || organization["type"].int == 4 && organization["permissions"][permission].flag
        }
        func named(_ list: JSON, open: (JSON) -> String?) -> [Snapshot.Named] {
            list.array.compactMap { v in
                guard let id = v["id"].text, let name = open(v) else { return nil }
                return Snapshot.Named(id: id, name: name, organizationID: v["organizationId"].text, readOnly: v["readOnly"].flag)
            }
        }
        return Snapshot(
            items: items,
            folders: named(raw["folders"]) { $0["name"].text.flatMap(ring.user.open) },
            collections: raw["collections"].array.compactMap { v in
                let organization = v["organizationId"].text
                guard let id = v["id"].text, let key = try? ring.base(organizationID: organization), let name = v["name"].text.flatMap(key.open) else { return nil }
                // Type 1 is a member's own corner of the organization: the server lets nobody touch it.
                let common = v["type"].int != 1
                return .init(id: id, name: name, organizationID: organization, readOnly: v["readOnly"].flag,
                             isRenamable: common && may("editAnyCollection", in: organization), isDeletable: common && may("deleteAnyCollection", in: organization))
            },
            organizations: raw["profile"]["organizations"].array.compactMap { v in
                guard let id = v["id"].text, let name = v["name"].text else { return nil }
                return .init(id: id, name: name, organizationID: nil, readOnly: false, isOwned: v["type"].int == 0, isManaged: [0, 1].contains(v["type"].int),
                             makesCollections: may("createNewCollections", in: id))
            },
            unreadable: ciphers.count - items.count, foldersAreShared: false)
    }

    /// Own items and folders only: what an organization lets one do is told by a whole sync.
    func change(after writes: [Done], _ call: Call) async throws -> (@Sendable (inout JSON) -> Void)? {
        var fresh: [(list: String, id: String, value: JSON?)] = []
        for write in writes {
            guard let list = write.path.first, ["ciphers", "folders"].contains(list) else { return nil }
            let rest = write.path.dropFirst(), id = rest.first
            var answer = write.answer
            switch (write.method, rest.count, rest.last) {
            case ("DELETE", 1, _) where list == "ciphers":
                fresh.append((list, id!, nil))
                continue
            case ("PUT", 2, "delete"): answer = try await call("GET", [list, id!], nil)
            case ("POST", 0, _), ("PUT", 1, _), ("PUT", 2, "restore"): break
            default: return nil
            }
            guard let made = answer["id"].text, id == nil || made == id, answer["organizationId"].isNull,
                  list == "folders" || answer["type"].int != nil else { return nil }
            fresh.append((list, made, answer))
        }
        return { [fresh] sync in
            for (list, id, value) in fresh {
                var all = sync[list].array
                let at = all.firstIndex { $0["id"].text == id }
                switch (at, value) {
                case (let at?, let value?): all[at] = value
                case (let at?, nil): all.remove(at: at)
                case (nil, let value?): all.append(value)
                case (nil, nil): break
                }
                sync[list] = .array(all)
            }
        }
    }

    func save(_ draft: ItemDraft, _ call: Call) async throws -> String {
        let ownKey = draft.original == nil ? await Self.keepsItemKeys(call) : false
        let body = try draft.body(ring: ring, ownKey: ownKey)
        let collections = JSON.array(draft.collectionIDs.map(JSON.string))
        if let original = draft.original {
            _ = try await call("PUT", ["ciphers", original.id], body)
            if draft.organizationID != nil, Set(draft.collectionIDs) != Set(original.collectionIDs) {
                _ = try await call("PUT", ["ciphers", original.id, "collections"], ["collectionIds": collections])
            }
            return original.id
        }
        let answer = if draft.organizationID == nil {
            try await call("POST", ["ciphers"], body)
        } else {
            try await call("POST", ["ciphers", "create"], ["cipher": body, "collectionIds": collections])
        }
        guard let id = answer["id"].text else { throw APIError.unreadable }
        return id
    }

    /// Since 2024.2.0. An older server drops the key without a word, and the item could never be opened again.
    static func keepsItemKeys(_ call: Call) async -> Bool {
        guard let version = try? await call("GET", ["config"], nil)["version"].text else { return false }
        return version.split(separator: ".").compactMap { Int($0) }.lexicographicallyPrecedes([2024, 2]) == false
    }

    func save(_ passkey: Passkey, in item: Item, _ call: Call) async throws {
        _ = try await call("PUT", ["ciphers", item.id], item.body(adding: passkey))
    }

    func remove(passkey credentialID: String, from item: Item, _ call: Call) async throws {
        _ = try await call("PUT", ["ciphers", item.id], item.body(removing: credentialID))
    }

    func trash(_ id: String, _ call: Call) async throws { _ = try await call("PUT", ["ciphers", id, "delete"], nil) }
    func restore(_ id: String, _ call: Call) async throws { _ = try await call("PUT", ["ciphers", id, "restore"], nil) }
    func deleteForever(_ id: String, _ call: Call) async throws { _ = try await call("DELETE", ["ciphers", id], nil) }

    func createFolder(_ name: String, _ call: Call) async throws -> String {
        guard let id = try await call("POST", ["folders"], ["name": .string(ring.user.seal(name))])["id"].text else { throw APIError.unreadable }
        return id
    }

    /// All or nothing, in one request.
    func add(_ entries: [VaultFile.Entry], _ call: Call) async throws {
        let ownKey = await Self.keepsItemKeys(call)
        let names = Array(Set(entries.compactMap(\.folder))), places = personalFolders
        let folders = try names.map { JSON.object(["id": JSON(places[$0]), "name": .string(try ring.user.seal($0))]) }
        let relations = entries.enumerated().compactMap { at, entry in
            entry.folder.flatMap(names.firstIndex).map { JSON.object(["key": .int(Int64(at)), "value": .int(Int64($0))]) }
        }
        do {
            _ = try await call("POST", ["ciphers", "import"], [
                "folders": .array(folders), "folderRelationships": .array(relations),
                "ciphers": .array(try entries.map { try $0.draft.body(ring: ring, ownKey: ownKey) }),
            ])
        } catch APIError.status(404) { try await addEach(entries, call) }
    }

    func renameFolder(_ id: String, to name: String, _ call: Call) async throws {
        _ = try await call("PUT", ["folders", id], ["name": .string(ring.user.seal(name))])
    }

    func deleteFolder(_ id: String, _ call: Call) async throws { _ = try await call("DELETE", ["folders", id], nil) }

    func createOrganization(_ name: String, collection: String, email: String, _ call: Call) async throws -> String {
        guard let owner = ring.privateKey else { throw VaultError.damaged }
        let key = try SymmetricKeyPair.generate(), pair = try RSAPrivateKey.generate()
        let answer = try await call("POST", ["organizations"], [
            "name": .string(name), "billingEmail": .string(email), "collectionName": .string(key.seal(collection)), "planType": 0,
            "key": .string(EncString.encrypt(key.rawData(), to: owner).description),
            "keys": ["publicKey": .string(pair.publicKey().base64EncodedString()),
                     "encryptedPrivateKey": .string(EncString.encrypt(pair.pkcs8(), with: key).description)],
        ])
        guard let id = answer["id"].text else { throw APIError.unreadable }
        return id
    }

    func deleteOrganization(_ id: String, passwordHash: String, code: String?, _ call: Call) async throws {
        _ = try await call("DELETE", ["organizations", id], ["masterPasswordHash": .string(passwordHash)])
    }
}
