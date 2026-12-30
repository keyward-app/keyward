import CoreGraphics
import Foundation
import KeywardKit
import Testing
@testable import KeywardPlugins

@Suite struct MapWalkTests {
    private let stands: [MapWalk.Stand] = [.init(id: "a", lane: 0, y: 100), .init(id: "b", lane: 1, y: 60), .init(id: "c", lane: 1, y: 140), .init(id: "d", lane: 2, y: 300)]
    private let ties: [(String, String)] = [("a", "c"), ("c", "d")]

    @Test func upAndDownStayInTheLane() {
        #expect(MapWalk.step(.down, from: "b", stands, ties) == "c" && MapWalk.step(.up, from: "c", stands, ties) == "b")
        #expect(MapWalk.step(.down, from: "c", stands, ties) == nil)
    }
    @Test func acrossItGoesAlongALineFirst() {
        #expect(MapWalk.step(.right, from: "a", stands, ties) == "c", "b is as near, and no line leads to it")
        #expect(MapWalk.step(.left, from: "b", stands, ties) == "a", "without a line the nearest")
        #expect(MapWalk.step(.right, from: "d", stands, ties) == nil)
    }
}

@Suite struct MapCameraTests {
    @Test func theZoomKeepsWhatIsUnderThePointer() {
        var camera = MapCamera()
        let at = CGPoint(x: 200, y: 100), before = camera.onMap(at)
        camera.zoom(by: 1.7, at: at)
        #expect(abs(camera.onMap(at).x - before.x) < 1e-9 && abs(camera.onMap(at).y - before.y) < 1e-9)
        camera.zoom(by: 100, at: at)
        #expect(camera.scale == MapCamera.most)
        camera.zoom(by: 0.0001, at: at)
        #expect(camera.scale == MapCamera.least)
    }
    @Test func theMapCannotBeLost() {
        var camera = MapCamera()
        camera.pan(by: CGSize(width: 99999, height: -99999))
        camera.hold(map: CGSize(width: 800, height: 600), in: CGSize(width: 400, height: 300))
        #expect(camera.offset.width <= 400 - MapCamera.margin && camera.offset.height >= MapCamera.margin - 600)
    }
    @Test func fittingShowsItAllAndNeverEnlarges() {
        #expect(MapCamera.fitting(CGSize(width: 1000, height: 500), in: CGSize(width: 500, height: 500)).scale == 0.5)
        #expect(MapCamera.fitting(CGSize(width: 100, height: 100), in: CGSize(width: 500, height: 500)).scale == 1)
    }
}

@Suite struct VaultGraphTests {
    @Test func theLevelsOfTheVaultAreThoseOfTheMap() {
        #expect(HealthLevel.allCases.map(\.place) == [.critical, .action, .warning, .healthy, .unknown])
    }

    @Test func anItemHasItsHomeAndThoseWithItsPassword() async throws {
        let graph = MapGraph(VaultParts(
            items: [.init(id: "1", kind: .login, name: "Spotify", folder: "h"), .init(id: "2", kind: .login, name: "Airbnb"), .init(id: "3", kind: .login, name: "Figma", organization: "o", collections: ["c"])],
            folders: [.init(id: "h", name: "Home")], collections: [.init(id: "c", name: "Common", organization: "o")], organizations: [.init(id: "o", name: "Studio")],
            reused: ["1": ["2"], "2": ["1"]], levels: ["1": (.critical, .reused(others: 1))]))
        let map = try MapModel.relations(of: "item:1", in: graph)
        #expect(map.points.map(\.id) == ["folder:h", "item:1", "item:2"])
        #expect(map.points[1].isAnchor && map.points[1].marks.first?.text == .app("health.reused"))
        #expect(try MapModel.relations(of: "item:3", in: graph).points.first?.id == "collection:c")
        #expect(try MapModel.relations(of: "item:2", in: graph).points.first?.id == "folder:")
    }

    @Test func membersReachWhatTheyWereGiven() throws {
        let parts = VaultParts(items: [.init(id: "3", kind: .login, name: "Figma", organization: "o", collections: ["c"])], folders: [],
                               collections: [.init(id: "c", name: "Common", organization: "o"), .init(id: "d", name: "Deep", organization: "o")], organizations: [.init(id: "o", name: "Studio")])
        let graph = MapGraph(parts, members: [.init(id: "m1", organization: "o", email: "anna@example.com", role: .owner, isMe: true, access: [:]),
                                              .init(id: "m2", organization: "o", email: "bo@example.com", role: .member, isMe: false, access: ["c": .read])])
        let map = try MapModel.access(to: "organization:o", in: graph)
        #expect(map.edges.filter { $0.a == "member:m2" }.map(\.b) == ["collection:c"] && map.edges.filter { $0.a == "member:m1" }.count == 2)
        #expect(map.points.first { $0.id == "member:m2" }?.marks.isEmpty == true, "whether they have two-step sign-in is not known, so nothing is said")
    }
}
