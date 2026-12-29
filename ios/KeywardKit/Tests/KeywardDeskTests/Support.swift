#if os(macOS)
import CryptoKit
import Foundation
@testable import KeywardFill
@testable import KeywardKit

private let key = try! SymmetricKeyPair.generate()

/// An item as the server would send it.
func entry(_ id: String, _ kind: ItemKind = .login, _ values: [String: String] = ["username": "me", "password": "tidal-Copper-94-lantern"], site: String? = nil, notes: String? = nil,
           fields: [CustomField] = [], more: JSON = [:]) -> Item {
    func seal(_ text: String) -> JSON { .string(try! key.seal(text)) }
    var raw: JSON = ["id": .string(id), "type": .int(Int64(kind.rawValue)), "name": seal(id), "revisionDate": "r1"]
    if let notes { raw["notes"] = seal(notes) }
    raw["fields"] = .array(fields.map { ["type": .int(Int64($0.kind.rawValue)), "name": seal($0.name), "value": seal($0.value)] })
    var part: JSON = [:]
    if case .object(let extra) = more { for (name, value) in extra { if name == kind.part { part = value } else { raw[name] = value } } }
    for (name, value) in values { part[name] = seal(value) }
    if let site { part["uris"] = [["uri": seal(site)]] }
    raw[kind.part] = part
    return Item(raw: raw, ring: KeyRing(user: key, profile: [:]))!
}

func context(_ url: String? = "https://example.com/login", _ kind: FieldKind = .username, isLogin: Bool = true, bundleID: String = "org.example") -> FillContext {
    FillContext(app: "App", bundleID: bundleID, pid: 5, url: url, field: FillField(kind: kind, role: "AXTextField", label: "", login: isLogin ? LoginPair(label: "", named: true) : nil))
}
#endif
