import CoreGraphics

/// Where a map's points stand, from the model and measured widths: `ui/core/src/map/layout.ts`, number for number.
/// The pivot lane is spread evenly and every other lane follows the mean of its placed neighbours, then is pushed
/// apart; a lane is as wide as its widest point or its caption. Measuring is the view's job.
public enum MapLayout {
    public struct Tokens: Hashable, Sendable {
        /// Where the first point may stand, and the least room under the last.
        public var top = 72.0, bottom = 32.0
        /// The least step between points of a lane, and the most for the pivot.
        public var gap = 56.0, maxStep = 136.0
        public var minLaneGap = 48.0, maxLaneGap = 320.0
        /// The least width the map is laid out for.
        public var minWidth = 560.0
        /// The gutter on either side.
        public var padX = 16.0
        /// A label's widest measure before it is capped, and the unit.
        public var cap = 288.0, unit = 8.0
        public init() {}
    }

    /// The outer lanes read towards the middle: the left lane's text ends at its point, the right lane's starts at it;
    /// the lanes between are pills.
    public enum Role: String, Sendable { case endLeft, endRight, pill }
    public static func role(of lane: Int, lanes: Int) -> Role { lane == 0 ? .endLeft : lane == lanes - 1 ? .endRight : .pill }

    /// Halves go up, as in the browser.
    private static func round(_ x: Double) -> Double { (x + 0.5).rounded(.down) }

    // MARK: Vertical

    /// Pushes the wanted positions apart by `gap`, keeps their mean, then brings the whole run inside and onto the
    /// 4-point half-step.
    static func spread(_ want: [Double], gap: Double, top: Double, bottom: Double) -> [Double] {
        guard !want.isEmpty else { return [] }
        let order = want.indices.sorted { (want[$0], $0) < (want[$1], $1) }
        var ys = order.map { want[$0] }
        for i in ys.indices.dropFirst() { ys[i] = max(ys[i], ys[i - 1] + gap) }
        let shift = order.indices.reduce(0) { $0 + (want[order[$1]] - ys[$1]) } / Double(ys.count)
        let low = ys[0] + shift, high = ys[ys.count - 1] + shift
        let fix = low < top ? top - low : high > bottom ? max(top - low, bottom - high) : 0
        var out = want
        for (at, i) in order.enumerated() { out[i] = round((ys[at] + shift + fix) / 4) * 4 }
        return out
    }

    /// Every point's middle on a canvas of `height`. A map with more points than fit runs past it: scroll.
    public static func vertical(_ map: MapModel, height: Double, _ t: Tokens = Tokens()) -> [String: Double] {
        let top = t.top, bottom = height - t.bottom
        var near: [String: [String]] = [:], y: [String: Double] = [:]
        for e in map.edges {
            near[e.a, default: []].append(e.b)
            if e.a != e.b { near[e.b, default: []].append(e.a) }
        }
        let lanes = Dictionary(grouping: map.points, by: \.lane)
        let pivot = lanes[map.pivot] ?? []
        let steps = Double(max(1, pivot.count - 1))
        let step = max(t.gap, min(t.maxStep, ((bottom - top) / steps / 8).rounded(.down) * 8))
        let span = step * Double(pivot.count - 1)
        for (i, p) in pivot.enumerated() { y[p.id] = round(top + (bottom - top - span) / 2 + Double(i) * step) }
        // The nearest to the pivot first, the left before the right.
        for lane in map.lanes.indices.filter({ $0 != map.pivot }).sorted(by: { (abs($0 - map.pivot), $0) < (abs($1 - map.pivot), $1) }) {
            guard let points = lanes[lane] else { continue }
            let below = (y.values.max() ?? top - t.gap) + t.gap
            let want = points.map { p in
                let ys = (near[p.id] ?? []).compactMap { y[$0] }
                return ys.isEmpty ? below : ys.reduce(0, +) / Double(ys.count)
            }
            for (p, at) in zip(points, spread(want, gap: t.gap, top: top, bottom: bottom)) { y[p.id] = at }
        }
        return y
    }

    // MARK: Fitting

    /// A lane is as wide as its widest point or its caption: no caption is cut.
    public static func laneWidths(_ map: MapModel, points: [String: Double], captions: [Double]) throws -> [Double] {
        var out = captions
        for p in map.points {
            guard let w = points[p.id] else { throw MapFault(description: "the point \"\(p.id)\" was not measured") }
            guard out.indices.contains(p.lane) else { throw MapFault(description: "the point \"\(p.id)\" stands in lane \(p.lane) of \(out.count)") }
            out[p.lane] = max(out[p.lane], w.rounded(.up))
        }
        return out
    }

    /// How far the lanes at their narrowest gaps run past the room.
    public static func overflow(_ lanes: [Double], room: Double, minLaneGap: Double = Tokens().minLaneGap) -> Double {
        lanes.reduce(0, +) + minLaneGap * Double(lanes.count - 1) - room
    }

    /// The labels' setting while the map is fitted: measure at one, ask for the `next`, until there is none.
    public struct Fit: Hashable, Sendable {
        var cap: Double
        /// The second line keeps only its marks.
        public private(set) var isCompact = false
        private(set) var tries = 0

        public init(_ t: Tokens = Tokens()) { cap = t.cap }
        init(cap: Double, isCompact: Bool, tries: Int) { (self.cap, self.isCompact, self.tries) = (cap, isCompact, tries) }

        /// The cap a label is painted at.
        public func paintCap(unit: Double = Tokens().unit) -> Double { max(unit * 18, cap) }

        /// `nil` when the lanes fit, or nothing more can be given up. The second line's words go first; only then are
        /// labels capped, at most four times.
        public func next(overflow: Double, lanes: Int, unit: Double = Tokens().unit) -> Fit? {
            if overflow <= 0 { return nil }
            if !isCompact { return Fit(cap: cap, isCompact: true, tries: 0) }
            if tries >= 4 { return nil }
            return Fit(cap: cap - (overflow / Double(lanes)).rounded(.up) - unit, isCompact: true, tries: tries + 1)
        }
    }

    // MARK: Horizontal

    public struct Lanes: Hashable, Sendable {
        /// The lanes' left edges.
        public let x: [Double]
        public let gap: Double
        /// Of the canvas: more than was asked for when that was too little.
        public let width: Double
    }

    /// Equal gaps, the whole centred.
    public static func horizontal(_ lanes: [Double], width: Double, _ t: Tokens = Tokens()) -> Lanes {
        let canvas = max(t.minWidth, width), sum = lanes.reduce(0, +)
        let gap = min(t.maxLaneGap, max(t.minLaneGap, ((canvas - t.padX * 2 - sum) / Double(max(1, lanes.count - 1))).rounded(.down)))
        var x: [Double] = [], at = round((canvas - sum - gap * Double(lanes.count - 1)) / 2)
        for w in lanes {
            x.append(at)
            at += w + gap
        }
        return Lanes(x: x, gap: gap, width: canvas)
    }

    /// A point's box and the ports its lines end on. An outer lane's port stands a half-step off the text.
    public struct Placed: Hashable, Sendable {
        public let left: Double
        /// A pill's; `nil`: as wide as its words.
        public let width: Double?
        public let portLeft: Double?
        public let portRight: Double?
    }

    public static func place(_ role: Role, laneX x: Double, laneWidth: Double, width: Double) -> Placed {
        let right = x + laneWidth
        return switch role {
        case .pill: Placed(left: x, width: laneWidth, portLeft: x, portRight: right)
        case .endLeft: Placed(left: right - width, width: nil, portLeft: nil, portRight: right + 4)
        case .endRight: Placed(left: x, width: nil, portLeft: x - 4, portRight: nil)
        }
    }

    /// A caption stands over its lane's text edge, never outside the gutters.
    public static func captionX(_ role: Role, laneX x: Double, laneWidth: Double, width: Double, canvas: Double, padX: Double = Tokens().padX) -> Double {
        let at = switch role {
        case .endLeft: x + laneWidth - width
        case .endRight: x
        case .pill: x + (laneWidth - width) / 2
        }
        return round(max(padX, min(canvas - padX - width, at)))
    }

    // MARK: Lines

    /// An edge from its left point to its right one, by lane.
    public struct Oriented: Hashable, Sendable {
        public let edge: MapEdge
        public let left: String
        public let right: String
    }

    public static func orient(_ map: MapModel) throws -> [Oriented] {
        let lane = Dictionary(map.points.map { ($0.id, $0.lane) }) { first, _ in first }
        return try map.edges.map { e in
            guard let a = lane[e.a], let b = lane[e.b] else { throw MapFault(description: "a line of the map joins a point it does not have: \"\(e.a)\" and \"\(e.b)\"") }
            return a < b ? Oriented(edge: e, left: e.a, right: e.b) : Oriented(edge: e, left: e.b, right: e.a)
        }
    }

    /// A horizontal bezier.
    public struct Curve: Hashable, Sendable {
        public let from, control1, control2, to: CGPoint
        /// Where the words stand.
        public let middle: CGPoint

        init(from a: CGPoint, to b: CGPoint) {
            let dx = max(24, (b.x - a.x) * 0.5)
            (from, to) = (a, b)
            (control1, control2) = (CGPoint(x: a.x + dx, y: a.y), CGPoint(x: b.x - dx, y: b.y))
            middle = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        }
    }

    public struct Port: Hashable, Sendable {
        public let point: String
        public let at: CGPoint
    }

    /// A curve for each edge, in their order, and each port they end on once.
    public static func draw(_ edges: [Oriented], placed: [String: Placed], y: [String: Double]) throws -> (curves: [Curve], ports: [Port]) {
        var ports: [Port] = [], known: Set<Port> = []
        let curves = try edges.map { e in
            guard let ax = placed[e.left]?.portRight, let ay = y[e.left], let bx = placed[e.right]?.portLeft, let by = y[e.right]
            else { throw MapFault(description: "the line \"\(e.left)\" to \"\(e.right)\" runs against its lanes") }
            let ends = [Port(point: e.left, at: CGPoint(x: ax, y: ay)), Port(point: e.right, at: CGPoint(x: bx, y: by))]
            for port in ends where known.insert(port).inserted { ports.append(port) }
            return Curve(from: ends[0].at, to: ends[1].at)
        }
        return (curves, ports)
    }

    // MARK: Focus

    /// What a point reaches and what reaches it. The edges are by their place in the list.
    public struct Paths: Hashable, Sendable {
        public let points: Set<String>
        public let edges: Set<Int>
    }

    public static func paths(through id: String, _ edges: [Oriented]) -> Paths {
        var points: Set = [id], seen: Set<Int> = []
        func walk(_ near: KeyPath<Oriented, String>, _ far: KeyPath<Oriented, String>) {
            let leaving = Dictionary(grouping: edges.indices) { edges[$0][keyPath: near] }
            var next = [id]
            while let at = next.popLast() {
                for i in leaving[at] ?? [] where seen.insert(i).inserted {
                    points.insert(edges[i][keyPath: far])
                    next.append(edges[i][keyPath: far])
                }
            }
        }
        walk(\.left, \.right)
        walk(\.right, \.left)
        return Paths(points: points, edges: seen)
    }

    /// The edges whose words are shown: a marked one unless the focus dims it, and those touching the point under the
    /// pointer when they are few enough to read.
    public static func chips(_ edges: [Oriented], focus: Paths?, hover: String?) -> [Int] {
        func touches(_ e: Oriented) -> Bool { hover != nil && (e.left == hover || e.right == hover) }
        let few = edges.count(where: touches) <= 6
        return edges.indices.filter { (edges[$0].edge.chip && focus?.edges.contains($0) ?? true) || (few && touches(edges[$0])) }
    }
}
