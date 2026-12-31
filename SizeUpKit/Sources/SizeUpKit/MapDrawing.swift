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
        public var x, y: Double
        public let width, height: Double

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

/// A mark's way to its next place: along the street that was ahead of it where the new place lies on that street, so
/// that it goes round a bend and not through the houses. Straight there otherwise.
public enum Glide {
    /// A place this far off the street ahead was not reached along it. In metres.
    private static let offStreet = 25.0

    public static func way(from: Point, to: Point, along ahead: [Point]) -> [Point] {
        var best: (off: Double, leg: Int)?
        for leg in ahead.indices.dropLast() {
            let a = ahead[leg], b = ahead[leg + 1]
            let narrow = cos(a.latitude * .pi / 180)
            let (x, y) = ((b.longitude - a.longitude) * narrow, b.latitude - a.latitude)
            let (u, v) = ((to.longitude - a.longitude) * narrow, to.latitude - a.latitude)
            let length = x * x + y * y
            let off = a.toward(b, by: length > 0 ? (u * x + v * y) / length : 0).metres(to: to)
            if off < (best?.off ?? offStreet) { best = (off, leg) }
        }
        guard let best else { return [from, to] }
        return [from] + ahead.prefix(best.leg + 1).dropFirst() + [to]
    }

    /// The point part of the way, 0 to 1, by length.
    public static func point(on way: [Point], at part: Double) -> Point? {
        let legs = zip(way, way.dropFirst()).map { $0.metres(to: $1) }
        let part = max(0, min(1, part))
        var left = part * legs.reduce(0, +)
        if part == 1 { return way.last }
        for (leg, length) in legs.enumerated() {
            if left <= length, length > 0 { return way[leg].toward(way[leg + 1], by: left / length) }
            left -= length
        }
        return way.last
    }
}

/// Where rigs go when they would lie over the call, another sign that stays, or each other: moved just clear, and drawn
/// with a line back to where they are. None is ever left out.
public enum MapSpread {
    /// On the screen, in points.
    public struct Move: Hashable, Sendable {
        public var x, y: Double
        public init(x: Double = 0, y: Double = 0) { (self.x, self.y) = (x, y) }
    }

    private static let step = 6.0, farthest = 240.0, directions = 16

    /// Where a label goes beside its rig: the first side that is free, right, left, below, above; else the right.
    public static func beside(_ box: MapTap.Box, width: Double, height: Double, clearOf taken: [MapTap.Box]) -> Move {
        let (across, down) = ((box.width + width) / 2, (box.height + height) / 2)
        let sides = [Move(x: across), Move(x: -across), Move(y: down), Move(y: -down)]
        return sides.first { move in
            !taken.contains { abs(box.x + move.x - $0.x) < (width + $0.width) / 2 && abs(box.y + move.y - $0.y) < (height + $0.height) / 2 }
        } ?? sides[0]
    }

    /// For the boxes that have to move, by how much. The first given keeps its place before the later ones.
    public static func moves(of boxes: [MapTap.Box], clearOf fixed: [MapTap.Box]) -> [String: Move] {
        var taken = fixed, moves: [String: Move] = [:]
        for box in boxes {
            func covered(_ move: Move) -> MapTap.Box? {
                taken.first { abs(box.x + move.x - $0.x) < (box.width + $0.width) / 2 && abs(box.y + move.y - $0.y) < (box.height + $0.height) / 2 }
            }
            var chosen = Move()
            if let under = covered(chosen) {
                // (away from what it lies on first, then to either side of that)
                let away = atan2(box.y - under.y, box.x - under.x)
                search: for far in stride(from: step, through: farthest, by: step) {
                    for turn in 0..<directions {
                        let side = Double((turn + 1) / 2) * (turn.isMultiple(of: 2) ? -1 : 1)
                        let angle = away + side * 2 * .pi / Double(directions)
                        let move = Move(x: far * cos(angle), y: far * sin(angle))
                        if covered(move) == nil {
                            chosen = move
                            break search
                        }
                    }
                }
            }
            if chosen != Move() { moves[box.id] = chosen }
            var there = box
            (there.x, there.y) = (box.x + chosen.x, box.y + chosen.y)
            taken.append(there)
        }
        return moves
    }
}
