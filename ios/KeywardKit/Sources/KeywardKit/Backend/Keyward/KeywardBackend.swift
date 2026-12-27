import CryptoKit
import Foundation

struct KeywardAPI: Sendable {
    let server: Server
    let deviceID: String
    private let http = HTTP()

    init(server: Server, deviceID: String) {
        self.server = server
        self.deviceID = deviceID
    }

    static func root(_ server: Server) -> URL { server.base.appending(path: "api/v1") }

    func prelogin(email: String) async throws -> Kdf {
        let v = try await post("prelogin", ["email": .string(email)])
        func number(_ name: String) -> UInt32? { v[name].int.flatMap(UInt32.init(exactly:)) }
        guard v["kdf_type"].text == "argon2id", let iterations = number("kdf_iters"), let memory = number("kdf_memory"),
              let lanes = number("kdf_parallel"), let salt = v["kdf_salt"].text.flatMap({ Data(base64Encoded: $0) }) else { throw APIError.unreadable }
        return try Kdf.salted(iterations: iterations, memoryKiB: memory, parallelism: lanes, salt: salt).checked()
    }

    func login(email: String, authHash: String) async throws -> (tokens: Tokens, protectedKey: String) {
        let v = try await post("login", ["email": .string(email), "auth_hash": .string(authHash), "device_id": .string(deviceID),
                                         "device_name": "keyward iOS", "platform": "ios"])
        guard let key = v["protected_private_key"].text else { throw APIError.unreadable }
        return (try Self.tokens(v), key)
    }

    func refresh(_ tokens: Tokens) async throws -> Tokens {
        do { return try Self.tokens(try await post("refresh", ["refresh_token": .string(tokens.refresh), "device_id": .string(deviceID)])) }
        catch APIError.badPassword, APIError.unauthorized { throw APIError.sessionEnded }
    }

    func call(_ method: String, _ path: [String], _ body: JSON? = nil, token: String? = nil) async throws -> JSON {
        try await JSON.exact(data(method, HTTP.path(Self.root(server), path), body, token: token))
    }

    func icon(domain: String, token: String) async throws -> Data {
        try await data("GET", Self.root(server).appending(path: "icons").appending(path: domain).appending(path: "icon.png"), nil, token: token)
    }

    func bankIcon(_ id: String, token: String) async throws -> Data {
        try await data("GET", HTTP.path(Self.root(server), ["cards", "banks", id]).appending(path: "icon.png"), nil, token: token)
    }

    private func post(_ path: String, _ body: JSON) async throws -> JSON { try await call("POST", [path], body) }

    // MARK: Attachment raw-byte operations

    func putAttachment(itemID: String, aid: String, blob: Data, token: String) async throws {
        let url = try HTTP.path(Self.root(server), ["items", itemID, "attachments", aid])
        let (status, body) = try await http.send("PUT", url, body: blob,
                                                 headers: ["Authorization": "Bearer \(token)",
                                                           "Content-Type": "application/octet-stream"])
        try Self.checkAttachmentPut(status, body)
    }

    static func checkAttachmentPut(_ status: Int, _ body: Data) throws {
        if (200..<300).contains(status) { return }
        if status == 404 { throw AttachmentError.noAccess }
        if status == 409 {
            let msg = ((try? JSON.exact(body)) ?? .null)["error"]["message"].text ?? ""
            if msg.contains("quota") { throw AttachmentError.quotaFull }
            throw AttachmentError.idTaken
        }
        try Self.check(status, body)
    }

    func getAttachment(itemID: String, aid: String, token: String) async throws -> Data {
        let url = try HTTP.path(Self.root(server), ["items", itemID, "attachments", aid])
        let (status, body) = try await http.send("GET", url, body: nil, headers: ["Authorization": "Bearer \(token)"])
        guard (200..<300).contains(status) else { try Self.check(status, body); return body }
        return body
    }

    func deleteAttachmentBlob(itemID: String, aid: String, token: String) async throws {
        let url = try HTTP.path(Self.root(server), ["items", itemID, "attachments", aid])
        let (status, body) = try await http.send("DELETE", url, body: nil, headers: ["Authorization": "Bearer \(token)"])
        if status == 404 || status == 204 { return }
        try Self.check(status, body)
    }

    private func data(_ method: String, _ url: URL, _ body: JSON?, token: String?) async throws -> Data {
        var headers = ["Accept": "application/json"]
        if body != nil { headers["Content-Type"] = "application/json" }
        if let token { headers["Authorization"] = "Bearer \(token)" }
        let (status, answer) = try await http.send(method, url, body: body?.data(), headers: headers)
        try Self.check(status, answer)
        return answer
    }

    private static func tokens(_ v: JSON) throws -> Tokens {
        guard let access = v["access_token"].text, let refresh = v["refresh_token"].text else { throw APIError.unreadable }
        return Tokens(access: access, refresh: refresh)
    }

    static func check(_ status: Int, _ body: Data) throws {
        if (200..<300).contains(status) { return }
        let error = ((try? JSON.exact(body)) ?? .null)["error"]
        if let phrase = RecoveryFlowError(code: error["code"].text) { throw phrase }
        switch status {
        case 500...: throw APIError.status(status)
        case 401:
            switch error["code"].text {
            case "invalid_credentials": throw APIError.badPassword
            case "second_factor_required", "second_factor_invalid": throw APIError.badTwoFactor
            default: throw APIError.unauthorized
            }
        case 409: throw APIError.conflict
        case 429: throw APIError.rateLimited
        default: throw error["message"].text.map { APIError.refused(String($0.prefix(200))) } ?? .status(status)
        }
    }
}

/// keyward-server. The unlock key is the spec's `enc_key`, with a second half
/// derived from it that seals the copy on this device: one key never serves two ciphers.
struct KeywardBackend: Backend {
    let api: KeywardAPI

    init(server: Server, deviceID: String) { api = KeywardAPI(server: server, deviceID: deviceID) }

    static func unlockKey(_ master: MasterKey) -> SymmetricKeyPair {
        let enc = KeywardCrypto.hkdf(master.bytes, "keyward:enc")
        return SymmetricKeyPair(enc: enc, mac: KeywardCrypto.hkdf(enc, "keyward:device-cache"))
    }

    static func authHash(_ master: MasterKey) -> String {
        KeywardCrypto.hkdf(master.bytes, "keyward:auth").withBytes { Data($0).base64EncodedString() }
    }

    static func privateKeys(_ protected: String, key: SymmetricKeyPair, userID: String) throws -> KeywardKeys {
        let pair = try KeywardCrypto.open(protected, key: key.enc.withBytes { SymmetricKey(data: $0) }, aad: Data(userID.utf8))
        guard pair.count == 64 else { throw CryptoError.badKeyLength(pair.count) }
        return try KeywardKeys(agreement: .init(rawRepresentation: pair.prefix(32)), signing: .init(rawRepresentation: pair.suffix(32)))
    }

    func signIn(email: String, password: String, second: SecondFactor?, newDeviceCode: String?, known: Account?) async throws -> SignInStep {
        let kdf = try await api.prelogin(email: email).checked(against: known?.kdf)
        let master = try MasterKey.derive(password: password, email: email, kdf: kdf)
        let key = Self.unlockKey(master)
        let (tokens, protectedKey) = try await api.login(email: email, authHash: Self.authHash(master))
        let sync = try await sync(token: tokens.access)
        guard let id = sync["profile"]["user_id"].text else { throw APIError.unreadable }
        _ = try Self.privateKeys(protectedKey, key: key, userID: id)
        let account = Account(id: id, email: email, server: api.server, kdf: kdf, protectedKey: protectedKey, privateKey: nil)
        return .done(Entry(account: account, tokens: tokens, remember: nil, key: key, sync: sync))
    }

    /// keyward-server has no second factor, so it never asks for one.
    func sendTwoFactorEmail(email: String, password: String) async throws { throw APIError.status(404) }

    func refresh(_ tokens: Tokens) async throws -> Tokens { try await api.refresh(tokens) }

    /// A sync does not say which organisation is the personal one, so that is asked and kept with it.
    func sync(token: String) async throws -> JSON {
        var answer = try await api.call("GET", ["sync"], token: token)
        guard answer["profile"].isObject, case .array(let organizations) = answer["orgs"] else { throw APIError.unreadable }
        var known: [JSON] = []
        for var organization in organizations {
            guard let id = organization["id"].text else { throw APIError.unreadable }
            organization["is_personal"] = try await api.call("GET", ["orgs", id], token: token)["is_personal"]
            known.append(organization)
        }
        answer["orgs"] = .array(known)
        return answer
    }

    func call(_ method: String, _ path: [String], _ body: JSON?, token: String) async throws -> JSON {
        try await api.call(method, path, body, token: token)
    }

    var endsOneSession: Bool { true }

    func sessions(token: String) async throws -> [Session] {
        guard case .array(let all) = try await api.call("GET", ["auth", "sessions"], token: token)["sessions"] else { throw APIError.unreadable }
        return try all.map { s in
            guard let id = s["id"].text else { throw APIError.unreadable }
            let place = s["place"]["country"].text.map { Session.Place(country: $0, city: s["place"]["city"].text) }
            return Session(id: id, name: s["device_name"].text, family: .init(keyward: s["platform"].text), isCurrent: s["current"] == .bool(true),
                           began: Session.date(s["created_at"]), seen: Session.date(s["last_seen_at"]),
                           firstAddress: s["created_ip"].text, address: s["last_ip"].text, place: place)
        }
    }

    func endSessions(_ ids: [String], token: String) async throws {
        _ = try await api.call("POST", ["auth", "sessions", "revoke"], ["ids": .array(ids.map(JSON.string))], token: token)
    }

    func icon(domain: String, token: String) async throws -> Data? { try await api.icon(domain: domain, token: token) }
    func banks(prefix: String, token: String) async throws -> JSON { try await api.call("GET", ["cards", "bins", prefix], token: token) }
    func bankIcon(_ id: String, token: String) async throws -> Data? { try await api.bankIcon(id, token: token) }

    func key(password: String, account: Account) throws -> SymmetricKeyPair {
        let key = Self.unlockKey(try MasterKey.derive(password: password, email: account.email, kdf: account.kdf))
        do { _ = try Self.privateKeys(account.protectedKey, key: key, userID: account.id) }
        catch CryptoError.macMismatch { throw APIError.badPassword }
        return key
    }

    func cacheKey(_ key: SymmetricKeyPair) -> SymmetricKeyPair {
        SymmetricKeyPair(enc: KeywardCrypto.hkdf(key.mac, "enc"), mac: KeywardCrypto.hkdf(key.mac, "mac"))
    }

    func open(_ sync: JSON, key: SymmetricKeyPair, account: Account) throws -> any VaultContents {
        KeywardContents(raw: sync, keys: try Self.privateKeys(account.protectedKey, key: key, userID: account.id), userID: account.id)
    }
}
