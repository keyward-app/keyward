import CoreGraphics
import Foundation
import KeywardKit
import Testing
@testable import KeywardPlugins

@Suite struct MapSceneTests {
    private func vault(_ n: Int = 3) -> VaultParts {
        VaultParts(items: (0..<n).map { .init(id: "i\($0)", kind: .login, name: "Item \($0)", organization: "o", collections: ["c"]) } + [.init(id: "own", kind: .note, name: "Own", folder: "f")],
                   folders: [.init(id: "f", name: "Work")], collections: [.init(id: "c", name: "Common", organization: "o")], organizations: [.init(id: "o", name: "Studio")],
                   reused: ["i0": ["i1", "own"], "i1": ["i0", "own"], "own": ["i0", "i1"]], levels: ["i0": (.critical, .reused(others: 2)), "i2": (.warning, .oldPassword(months: 20))])
    }
    private var people: [VaultParts.Person] {
        [.init(id: "a", organization: "o", email: "anna@example.com", role: .owner, isMe: true, access: [:]), .init(id: "b", organization: "o", email: "ben@example.com", role: .member, isMe: false, access: ["c": .read]),
         .init(id: "d", organization: "o", email: "dan@example.com", role: .member, isMe: false, access: ["c": .write], isWaiting: true)]
    }
    private func scene(_ map: MapModel, _ room: CGSize) throws -> MapScene {
        try MapScene(map, widths: Dictionary(uniqueKeysWithValues: map.points.map { ($0.id, 160) }), captions: map.lanes.map { _ in 90 }, room: room)
    }

    @Test func nothingLiesOverAnotherAndAllIsOnTheMap() throws {
        for n in [1, 3, 40] {
            let map = try MapModel.access(to: "organization:o", in: MapGraph(vault(n), members: people))
            for room in [CGSize(width: 300, height: 200), CGSize(width: 1400, height: 900)] {
                let scene = try scene(map, room), whole = CGRect(origin: .zero, size: scene.size)
                #expect(scene.size.width >= room.width && scene.size.height >= room.height)
                for (at, box) in scene.boxes.enumerated() {
                    #expect(whole.contains(box.frame), "\(box.id) of \(n)")
                    #expect(!scene.boxes[..<at].contains { $0.frame.intersects(box.frame) }, "\(box.id) of \(n)")
                }
            }
        }
    }

    @Test func aPointTellsItsLines() throws {
        let scene = try scene(.relations(of: "item:i0", in: MapGraph(vault())), CGSize(width: 900, height: 600))
        #expect(Set(scene.ties(of: "item:i0").map(\.other.id)) == ["collection:c", "item:i1", "item:own"])
        #expect(scene.ties(of: "nobody").isEmpty)
    }

    @Test func wordsAreFilledOnce() {
        let text = MapText.app("k", ["a": .raw("{b}"), "b": .raw("no"), "n": .number(2), "l": .list([.raw("x"), .raw("y")])])
        let said = text.said(locale: Locale(identifier: "en")) { key, n in "\(key) \(n ?? 0) {a} {l} {gone}" } plugin: { _, _ in "" }
        #expect(said == "k 2 {b} x and y {gone}")
    }

    @Test func everyWordOfTheMapsIsInTheCatalogue() throws {
        struct Catalogue: Decodable { let strings: [String: JSON] }
        let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../Resources/Localizable.xcstrings")
        let strings = try JSONDecoder().decode(Catalogue.self, from: Data(contentsOf: file)).strings
        let graph = MapGraph(vault(), members: people)
        var keys = Set<String>()
        for map in try [MapModel.access(to: "organization:o", in: graph)] + ["i0", "i1", "i2", "own"].map({ try MapModel.relations(of: "item:\($0)", in: graph) }) {
            for text in map.texts { keys.formUnion(text.keys) }
        }
        let source = try ["Map/Maps.swift", "Map/MapGraph.swift", "Desk/VaultGraph.swift"].map {
            try String(contentsOf: file.deletingLastPathComponent().appending(path: "../KeywardKit/Sources/KeywardPlugins/\($0)"), encoding: .utf8)
        }.joined()
        for m in source.matches(of: /"((map|perm|level|kind|health|role|status|count)\.[A-Za-z_.]+)"/) { keys.insert(String(m.1)) }
        for level in ["critical", "action", "warning", "healthy", "unknown"] { keys.insert("level.\(level)") }
        for role in OrganizationRole.allCases { keys.insert("role.\(role.rawValue)") }
        for reach in ["manage", "edit", "editHidden", "read", "readHidden"] { keys.insert("perm.\(reach)") }
        func forms(_ local: JSON) -> [String] {
            if case .object(let all) = local["variations"]["plural"] { return all.values.compactMap { $0["stringUnit"]["value"].text } }
            return [local["stringUnit"]["value"].text].compactMap { $0 }
        }
        func holes(_ words: String) -> Set<String> { Set(words.matches(of: /\{\w+\}|%lld/).map { String($0.0) }) }
        for key in keys.sorted() {
            let en = forms(strings[key]?["localizations"]["en"] ?? .null), ru = forms(strings[key]?["localizations"]["ru"] ?? .null)
            #expect(!en.isEmpty && !ru.isEmpty, "\(key)")
            #expect(Set((en + ru).map(holes)).count == 1, "\(key)")
        }
    }
}
