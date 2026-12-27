import Foundation

extension Server {
    private var cloud: String? { self == .us ? "bitwarden.com" : self == .eu ? "bitwarden.eu" : nil }

    var api: URL { cloud.map { URL(string: "https://api.\($0)")! } ?? base.appending(path: "api") }
    var identity: URL { cloud.map { URL(string: "https://identity.\($0)")! } ?? base.appending(path: "identity") }
    var icons: URL { cloud == nil ? base.appending(path: "icons") : URL(string: "https://icons.bitwarden.net")! }
}

enum LoginAnswer: Sendable {
    case done(tokens: Tokens, key: String, privateKey: String?, rememberToken: String?)
    case twoFactor(providers: [Int], answers: JSON)
    case newDevice
}

struct BitwardenAPI: Sendable {
    let server: Server
    let deviceID: String
    private let http = HTTP()

    init(server: Server, deviceID: String) {
        self.server = server
        self.deviceID = deviceID
    }

    // MARK: Identity

    func prelogin(email: String) async throws -> Kdf {
        let (status, body) = try await send("POST", server.identity.appending(path: "accounts/prelogin"), json: ["email": .string(email)])
        try Self.check(status, body)
        let v = try Self.object(body)
        guard let iterations = v["kdfIterations"].int.flatMap(UInt32.init(exactly:)) else { throw APIError.unreadable }
        switch v["kdf"].int {
        case 0:
            return try Kdf.pbkdf2(iterations: iterations).checked()
        case 1:
            guard let memory = v["kdfMemory"].int.flatMap(UInt32.init(exactly:)),
                  let lanes = v["kdfParallelism"].int.flatMap(UInt32.init(exactly:)) else { throw APIError.unreadable }
            return try Kdf.argon2id(iterations: iterations, memoryMiB: memory, parallelism: lanes).checked()
        default:
            throw APIError.unreadable
        }
    }

    func login(email: String, passwordHash: String, second: SecondFactor? = nil, newDeviceCode: String? = nil) async throws -> LoginAnswer {
        var form = [
            ("grant_type", "password"), ("scope", "api offline_access"), ("client_id", "mobile"),
            ("username", email), ("password", passwordHash),
            ("deviceType", "1"), ("deviceIdentifier", deviceID), ("deviceName", "keyward iOS"),
        ]
        var typed = newDeviceCode != nil
        switch second {
        case .code(let provider, let token, let remember):
            typed = true
            form += [("twoFactorProvider", String(provider)), ("twoFactorToken", token), ("twoFactorRemember", remember ? "1" : "0")]
        case .remembered(let token):
            form += [("twoFactorProvider", "5"), ("twoFactorToken", token), ("twoFactorRemember", "0")]
        case nil: break
        }
        if let newDeviceCode { form.append(("newDeviceOtp", newDeviceCode)) }
        let (status, body) = try await send("POST", server.identity.appending(path: "connect/token"), form: form,
                                            headers: ["auth-email": Data(email.utf8).base64URL])
        return try Self.readLogin(status, body, typedCode: typed)
    }

    static func readLogin(_ status: Int, _ body: Data, typedCode: Bool) throws -> LoginAnswer {
        let v = (try? JSON.parse(body)) ?? .null
        guard (200..<300).contains(status) else {
            let words = [v["error_description"].text, v["errorModel"]["message"].text].compactMap { $0?.lowercased() }
            if words.contains("invalid new device otp") { throw APIError.badNewDeviceCode }
            if words.contains("new device verification required") {
                if typedCode { throw APIError.badNewDeviceCode }
                return .newDevice
            }
            if case .array(let providers) = v["twoFactorProviders"] {
                if typedCode { throw APIError.badTwoFactor }
                return .twoFactor(providers: providers.compactMap(\.int), answers: v["twoFactorProviders2"])
            }
            try check(status, body, typedCode: typedCode)
            throw APIError.status(status)
        }
        guard let access = v["access_token"].text, let refresh = v["refresh_token"].text, let key = v["key"].text else {
            throw APIError.unreadable
        }
        return .done(tokens: Tokens(access: access, refresh: refresh), key: key,
                     privateKey: v["privateKey"].text, rememberToken: v["twoFactorToken"].text)
    }

    func sendTwoFactorEmail(email: String, passwordHash: String) async throws {
        let (status, body) = try await send(
            "POST", server.api.appending(path: "two-factor/send-email-login"),
            json: ["email": .string(email), "masterPasswordHash": .string(passwordHash), "deviceIdentifier": .string(deviceID)],
            headers: ["auth-email": Data(email.utf8).base64URL])
        try Self.check(status, body)
    }

    /// The server may rotate the refresh token; the new one must replace the old.
    func refresh(_ tokens: Tokens) async throws -> Tokens {
        let (status, body) = try await send(
            "POST", server.identity.appending(path: "connect/token"),
            form: [("grant_type", "refresh_token"), ("client_id", "mobile"), ("refresh_token", tokens.refresh)])
        let v = (try? JSON.parse(body)) ?? .null
        if v["error"].text == "invalid_grant" { throw APIError.sessionEnded }
        try Self.check(status, body)
        guard let access = v["access_token"].text else { throw APIError.unreadable }
        return Tokens(access: access, refresh: v["refresh_token"].text ?? tokens.refresh)
    }

    // MARK: Vault

    func call(_ method: String, _ segments: [String], query: [URLQueryItem] = [], json: JSON? = nil, token: String) async throws -> JSON {
        var url = try HTTP.path(server.api, segments)
        if !query.isEmpty { url.append(queryItems: query) }
        var (status, body) = try await send(method, url, json: json, headers: ["Authorization": "Bearer \(token)"])
        // The server is restarting behind its proxy. Only reading is safe to repeat.
        for pause in [2, 5, 8] where method == "GET" && (502...504).contains(status) {
            try await Task.sleep(for: .seconds(pause))
            (status, body) = try await send(method, url, headers: ["Authorization": "Bearer \(token)"])
        }
        if status == 401 { throw APIError.unauthorized }
        try Self.check(status, body)
        return body.isEmpty ? .null : try JSON.parse(body)
    }

    /// The file itself, after the server gave the attachment its id.
    func putAttachment(itemID: String, aid: String, name: String, blob: Data, token: String) async throws {
        let boundary = "keyward-\(UUID().uuidString)"
        var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"data\"; filename=\"\(name)\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8)
        body += blob
        body += Data("\r\n--\(boundary)--\r\n".utf8)
        let (status, answer) = try await send("POST", HTTP.path(server.api, ["ciphers", itemID, "attachment", aid]), file: body,
                                              headers: ["Authorization": "Bearer \(token)", "Content-Type": "multipart/form-data; boundary=\(boundary)"])
        if status == 401 { throw APIError.unauthorized }
        try Self.check(status, answer)
    }

    /// Anything but an object is refused: it would otherwise read as an empty vault
    /// and overwrite a good snapshot.
    func sync(token: String) async throws -> JSON {
        let answer = try await call("GET", ["sync"], query: [URLQueryItem(name: "excludeDomains", value: "true")], token: token)
        guard answer.isObject, answer["profile"].isObject else { throw APIError.unreadable }
        return answer
    }

    // MARK: Transport

    private func send(_ method: String, _ url: URL, json: JSON? = nil, form: [(String, String)]? = nil, file: Data? = nil,
                      headers: [String: String] = [:]) async throws -> (Int, Data) {
        // Without the client name bitwarden.com answers a sign-in with an empty 400.
        var all = ["Accept": "application/json", "Device-Type": "1", "Bitwarden-Client-Name": "mobile", "Bitwarden-Client-Version": "2025.1.0",
                   "User-Agent": "Bitwarden_Mobile/2025.1.0 (iOS)"].merging(headers) { $1 }
        var body = file
        if let json {
            body = try json.data()
            all["Content-Type"] = "application/json"
        } else if let form {
            body = Data(form.map { "\($0)=\(Self.escape($1))" }.joined(separator: "&").utf8)
            all["Content-Type"] = "application/x-www-form-urlencoded"
        }
        return try await http.send(method, url, body: body, headers: all)
    }

    static func escape(_ text: String) -> String {
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return text.addingPercentEncoding(withAllowedCharacters: plain)!
    }

    private static func object(_ body: Data) throws -> JSON {
        guard let v = try? JSON.parse(body), v.isObject else { throw APIError.unreadable }
        return v
    }

    private static func check(_ status: Int, _ body: Data, typedCode: Bool = false) throws {
        if (200..<300).contains(status) { return }
        if status == 429 { throw APIError.rateLimited }
        let v = (try? JSON.parse(body)) ?? .null
        let message = v["errorModel"]["message"].text ?? v["message"].text
        if v["error_description"].text == "invalid_username_or_password" || message?.hasPrefix("Username or password is incorrect") == true {
            throw APIError.badPassword
        }
        if message?.contains("out of date") == true { throw APIError.conflict }
        if typedCode, status == 400 { throw APIError.badTwoFactor }
        if let message { throw APIError.refused(String(message.prefix(200))) }
        throw APIError.status(status)
    }
}
