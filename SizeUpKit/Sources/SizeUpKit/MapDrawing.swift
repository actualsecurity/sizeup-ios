import Foundation

/// What a mark is, the most important first: it is drawn over those after it, and they make room for it.
public enum MapRank: Int, CaseIterable, Sendable, Comparable {
    case call, rig, nearestHydrant, closure, sitePoint, hydrant, firehouse, person, layer
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    /// Never left out to make room.
    public var isAlwaysShown: Bool { self == .call || self == .rig || self == .nearestHydrant }
}

/// Which outline is the call's building: the one its point lies in, else the nearest within `reach`. Nil: only the pin.
public enum MapOutline {
    public static let reach = 15.0

    public static func ofCall(at point: Point, among rings: [[Point]]) -> [Point]? {
        let flat = Flat(point)
        let rings = rings.filter { $0.count >= 3 }
        let around = rings.filter { contains(point, $0) }
        // (a building inside another's outline: the smaller is the better answer)
        if let inside = around.min(by: { area($0, flat) < area($1, flat) }) { return inside }
        let near = rings.map { ring in (ring: ring, metres: flat.closest(on: ring + [ring[0]]).metres) }.filter { $0.metres <= reach }
        return near.min { $0.metres < $1.metres }?.ring
    }

    static func contains(_ point: Point, _ ring: [Point]) -> Bool {
        var isInside = false
        var last = ring[ring.count - 1]
        for next in ring {
            if (next.latitude > point.latitude) != (last.latitude > point.latitude),
               point.longitude < (last.longitude - next.longitude) * (point.latitude - next.latitude) / (last.latitude - next.latitude) + next.longitude {
                isInside.toggle()
            }
            last = next
        }
        return isInside
    }

    private static func area(_ ring: [Point], _ flat: Flat) -> Double {
        let at = ring.map { flat.xy($0) }
        var sum = 0.0
        for i in at.indices {
            let (a, b) = (at[i], at[(i + 1) % at.count])
            sum += a.0 * b.1 - b.0 * a.1
        }
        return abs(sum) / 2
    }
}

/// Which mark a tap means. Each takes taps over at least 44 points each way; of those under the finger the most
/// important wins, then the nearest.
public enum MapTap {
    public static let least = 44.0

    /// A mark's box on the screen: its middle and its size, in points.
    public struct Box: Sendable {
        public let id: String
        public let rank: MapRank
        public let x, y, width, height: Double

        public init(id: String, rank: MapRank, x: Double, y: Double, width: Double, height: Double) {
            (self.id, self.rank, self.x, self.y, self.width, self.height) = (id, rank, x, y, width, height)
        }
    }

    public static func hit(_ boxes: [Box], x: Double, y: Double) -> String? {
        boxes.filter { abs($0.x - x) <= max($0.width, least) / 2 && abs($0.y - y) <= max($0.height, least) / 2 }
            .min { ($0.rank, hypot($0.x - x, $0.y - y)) < ($1.rank, hypot($1.x - x, $1.y - y)) }?.id
    }
}

extension Point {
    /// Part of the way to `other`, 0 to 1: a rig's mark on its way to where the rig is now.
    public func toward(_ other: Point, by part: Double) -> Point {
        let part = min(1, max(0, part))
        return Point(latitude: latitude + (other.latitude - latitude) * part, longitude: longitude + (other.longitude - longitude) * part)
    }
}
