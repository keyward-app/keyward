import Foundation

/// The writes of a vault that has no server, applied to its own copy in the form Bitwarden's API gives.
struct LocalVault: Sendable {
    private(set) var sync: JSON

    static func empty(id: String, email: String) -> JSON {
        ["profile": ["id": .string(id), "email": .string(email), "organizations": []], "folders": [], "collections": [], "ciphers": []]
    }

    mutating func call(_ method: String, _ path: [String], _ body: JSON?, now: Date = .now) throws -> JSON {
        guard let list = path.first, ["ciphers", "folders"].contains(list) else { throw APIError.status(404) }
        let date = JSON.string(now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true)))
        var all = sync[list].array
        if method == "POST", path.count == 1, var new = body {
            new["id"] = .string(UUID().uuidString.lowercased())
            new["revisionDate"] = date
            new["creationDate"] = date
            all.append(new)
            sync[list] = .array(all)
            return new
        }
        guard path.count > 1, let at = all.firstIndex(where: { $0["id"].text == path[1] }) else { throw APIError.status(404) }
        var one = all[at]
        switch (method, path.count > 2 ? path[2] : "") {
        case ("DELETE", ""):
            all.remove(at: at)
            sync[list] = .array(all)
            return .null
        case ("PUT", "delete"): one["deletedDate"] = date
        case ("PUT", "restore"): one["deletedDate"] = .null
        case ("PUT", ""):
            guard let body else { throw APIError.status(400) }
            let kept = one
            one = body
            for name in ["id", "creationDate", "deletedDate"] { one[name] = kept[name] }
        default: throw APIError.status(404)
        }
        one["revisionDate"] = date
        all[at] = one
        sync[list] = .array(all)
        return one
    }
}
