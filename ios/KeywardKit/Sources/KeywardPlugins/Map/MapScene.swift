import CoreGraphics
import Foundation

/// A map laid out for a window: every point's box, the lines between them and the lanes' words. Every lane is of pills.
public struct MapScene: Sendable {
    public struct Box: Identifiable, Sendable {
        public let point: MapPoint, frame: CGRect
        public var id: String { point.id }
    }
    public struct Caption: Sendable { public let text: MapText, middle: CGPoint }

    public static let pill = 46.0
    public let boxes: [Box]
    public let captions: [Caption]
    public let edges: [MapLayout.Oriented]
    public let curves: [MapLayout.Curve]
    public let size: CGSize

    /// `widths`: of each point by its id, `captions`: of each lane's words, as the view measured them.
    public init(_ map: MapModel, widths: [String: Double], captions: [Double], room: CGSize) throws {
        let t = MapLayout.Tokens()
        let lanes = try MapLayout.laneWidths(map, points: widths, captions: captions)
        let most = Dictionary(grouping: map.points, by: \.lane).values.map(\.count).max() ?? 1
        let height = max(room.height, t.top + t.bottom + t.gap * Double(most - 1))
        let least = lanes.reduce(0, +) + t.minLaneGap * Double(max(0, lanes.count - 1)) + t.padX * 2
        let across = MapLayout.horizontal(lanes, width: max(room.width, least)), y = MapLayout.vertical(map, height: height)
        let placed = Dictionary(uniqueKeysWithValues: map.points.map { ($0.id, MapLayout.place(.pill, laneX: across.x[$0.lane], laneWidth: lanes[$0.lane], width: lanes[$0.lane])) })
        edges = try MapLayout.orient(map)
        curves = try MapLayout.draw(edges, placed: placed, y: y).curves
        boxes = map.points.map { Box(point: $0, frame: CGRect(x: across.x[$0.lane], y: (y[$0.id] ?? 0) - Self.pill / 2, width: lanes[$0.lane], height: Self.pill)) }
        self.captions = zip(map.lanes, lanes.indices).map { Caption(text: $0, middle: CGPoint(x: across.x[$1] + lanes[$1] / 2, y: 24)) }
        size = CGSize(width: across.width, height: max(height, (y.values.max() ?? 0) + t.bottom))
    }

    public var stands: [MapWalk.Stand] { boxes.map { MapWalk.Stand(id: $0.id, lane: $0.point.lane, y: $0.frame.midY) } }
    public var ties: [(String, String)] { edges.map { ($0.left, $0.right) } }

    /// What is told of a point besides its name: each line's words and the point at its other end.
    public func ties(of id: String) -> [(words: MapText, other: MapPoint)] {
        edges.compactMap { e in
            guard e.left == id || e.right == id else { return nil }
            let other = e.left == id ? e.right : e.left
            return boxes.first { $0.id == other }.map { (e.edge.words, $0.point) }
        }
    }
}

extension MapText {
    /// `app`: the app's words by a key; with a number they are in the form that goes with it. `{name}` in them is filled from the arguments.
    public func said(locale: Locale, app: (String, Int?) -> String, plugin: (String, PluginText) -> String) -> String {
        func say(_ text: MapText) -> String {
            switch text {
            case .raw(let words): return words
            case .plugin(let id, let words): return plugin(id, words)
            case .number(let n): return n.formatted(.number.locale(locale))
            case .list(let all): return all.map(say).formatted(.list(type: .and).locale(locale))
            case .app(let key, let args):
                let n: Int? = if case .number(let n)? = args["n"] { n } else { nil }
                // Once over the words, so that braces in what is put in stay braces.
                return app(key, n).replacing(/\{(\w+)\}/) { m in args[String(m.1)].map(say) ?? String(m.0) }
            }
        }
        return say(self)
    }

    /// Every key of the app's in it.
    public var keys: Set<String> {
        switch self {
        case .app(let key, let args): args.values.reduce(into: [key]) { $0.formUnion($1.keys) }
        case .list(let all): all.reduce(into: []) { $0.formUnion($1.keys) }
        default: []
        }
    }
}

extension MapModel {
    public var texts: [MapText] {
        [title, place] + lanes + points.flatMap { [$0.label, $0.sub] + $0.marks.map(\.text) } + edges.map(\.words) + findings.map(\.text) + legend.map(\.text)
    }
}
