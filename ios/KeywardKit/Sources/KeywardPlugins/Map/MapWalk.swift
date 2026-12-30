import CoreGraphics

/// The arrow keys on a map.
public enum MapWalk {
    public struct Stand: Hashable, Sendable {
        public let id: String, lane: Int, y: Double
        public init(id: String, lane: Int, y: Double) { (self.id, self.lane, self.y) = (id, lane, y) }
    }
    public enum Way: Sendable { case up, down, left, right }

    /// Up and down in the lane; across along a line first, else to the nearest of the next lane.
    public static func step(_ way: Way, from id: String, _ stands: [Stand], _ ties: [(String, String)]) -> String? {
        guard let at = stands.first(where: { $0.id == id }) else { return stands.min { ($0.lane, $0.y) < ($1.lane, $1.y) }?.id }
        switch way {
        case .up: return stands.filter { $0.lane == at.lane && $0.y < at.y }.max { $0.y < $1.y }?.id
        case .down: return stands.filter { $0.lane == at.lane && $0.y > at.y }.min { $0.y < $1.y }?.id
        case .left, .right:
            let there = stands.filter { way == .left ? $0.lane < at.lane : $0.lane > at.lane }
            let tied = Set(ties.compactMap { $0.0 == id ? $0.1 : $0.1 == id ? $0.0 : nil })
            let along = there.filter { tied.contains($0.id) }
            return (along.isEmpty ? there : along).min { (abs($0.lane - at.lane), abs($0.y - at.y), $0.y) < (abs($1.lane - at.lane), abs($1.y - at.y), $1.y) }?.id
        }
    }
}

/// What part of a map the window shows.
public struct MapCamera: Hashable, Sendable {
    public static let least = 0.4, most = 2.5
    /// So much of the map always stays in sight.
    public static let margin = 80.0

    public private(set) var scale = 1.0
    public private(set) var offset = CGSize.zero
    public init() {}

    public func onMap(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - offset.width) / scale, y: (p.y - offset.height) / scale) }

    public mutating func zoom(by factor: Double, at p: CGPoint) {
        let still = onMap(p)
        scale = min(Self.most, max(Self.least, scale * factor))
        offset = CGSize(width: p.x - still.x * scale, height: p.y - still.y * scale)
    }
    public mutating func pan(by d: CGSize) { offset = CGSize(width: offset.width + d.width, height: offset.height + d.height) }

    public mutating func hold(map: CGSize, in room: CGSize) {
        func kept(_ at: Double, _ size: Double, _ room: Double) -> Double { min(max(at, Self.margin - size * scale), max(room - Self.margin, 0)) }
        offset = CGSize(width: kept(offset.width, map.width, room.width), height: kept(offset.height, map.height, room.height))
    }

    /// The whole map in the middle; a small one is not enlarged.
    public static func fitting(_ map: CGSize, in room: CGSize) -> MapCamera {
        var camera = MapCamera()
        guard map.width > 0, map.height > 0 else { return camera }
        camera.scale = min(1, max(least, min(room.width / map.width, room.height / map.height)))
        camera.offset = CGSize(width: max(0, (room.width - map.width * camera.scale) / 2), height: max(0, (room.height - map.height * camera.scale) / 2))
        return camera
    }
}
