import Foundation
import KeywardKit
import Testing
@testable import KeywardPlugins

/// What a plugin answers, on made-up data. `hashicorp` and `kube` are the plugins' own records (`KEYWARD_STAND_OUT`),
/// Kubernetes with one example of each operation and kind; `ssh` and `vaultwarden` are written by hand after their `stand.rs`.
struct Stand {
    static let names = ["hashicorp", "kube", "ssh", "vaultwarden"]
    let json: JSON

    init(_ name: String) throws {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        json = try JSONDecoder().decode(JSON.self, from: Data(contentsOf: url))
    }

    var views: [(route: String, page: JSON)] {
        guard case .object(let v) = json["views"] else { return [] }
        return v.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }
    var acts: [JSON] { json["acts"].array }

    func page(_ route: String) throws -> ScreenPage { try json["views"][route].read() }
    func reply(_ op: String, _ payload: JSON? = nil) throws -> ScreenReply {
        try #require(acts.first { $0["op"] == .string(op) && (payload == nil || $0["payload"] == payload) })["reply"].read()
    }
}

extension JSON {
    func read<T: Decodable>(_: T.Type = T.self) throws -> T { try JSONDecoder().decode(T.self, from: data()) }
    init(encoding value: some Encodable) throws { self = try JSONDecoder().decode(JSON.self, from: JSONEncoder().encode(value)) }
    init(parsing text: String) throws { self = try JSONDecoder().decode(JSON.self, from: Data(text.utf8)) }
}

extension ScreenNode {
    /// Itself and everything under it.
    var deep: [ScreenNode] {
        switch self {
        case .section(let s): [self] + s.body.flatMap(\.deep)
        case .tabs(let t): [self] + t.tabs.flatMap(\.body).flatMap(\.deep)
        default: [self]
        }
    }
}
