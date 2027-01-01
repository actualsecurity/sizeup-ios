import Foundation

/// Marks that lie on each other: one mark with a count, and a tap lists them. None is ever left out for another.
public enum MapStacks {
    /// Middles this near, in points, lie on each other.
    public static let near = 20.0

    public struct Spot: Sendable {
        public let id: String
        public let priority: Int
        public let x, y: Double
        public init(id: String, priority: Int, x: Double, y: Double) { (self.id, self.priority, self.x, self.y) = (id, priority, x, y) }
    }

    /// Whose sign a stack shows, the lowest first: a hazard, the least hose, a site point, a hydrant, a firehouse,
    /// a photo last.
    public static func priority(_ rank: MapRank, isHazard: Bool, isPhoto: Bool) -> Int {
        if isHazard { return 0 }
        if isPhoto { return 5 }
        return switch rank {
        case .nearestHydrant: 1
        case .sitePoint: 2
        case .hydrant: 3
        default: 4
        }
    }

    /// Each stack's ids, the one shown first.
    public static func of(_ spots: [Spot]) -> [[String]] {
        var stacks: [(head: Spot, ids: [String])] = []
        for spot in spots.sorted(by: { ($0.priority, $0.id) < ($1.priority, $1.id) }) {
            if let at = stacks.firstIndex(where: { hypot($0.head.x - spot.x, $0.head.y - spot.y) < near }) {
                stacks[at].ids.append(spot.id)
            } else {
                stacks.append((spot, [spot.id]))
            }
        }
        return stacks.map(\.ids)
    }
}

/// Where the call's pin has its head. Its tip stays on the building.
public enum PinSide: String, CaseIterable, Sendable {
    case above, left, right, below

    /// The box the pin takes with its tip at `x`, `y`: `wide` across its head and `long` from the head's far edge to the tip.
    public func box(x: Double, y: Double, wide: Double, long: Double) -> MapTap.Box {
        let (middle, size): ((Double, Double), (Double, Double)) = switch self {
        case .above: ((x, y - long / 2), (wide, long))
        case .below: ((x, y + long / 2), (wide, long))
        case .left: ((x - long / 2, y), (long, wide))
        case .right: ((x + long / 2, y), (long, wide))
        }
        return MapTap.Box(id: "call", rank: .call, x: middle.0, y: middle.1, width: size.0, height: size.1)
    }

    /// The first side on which the head covers none of `taken` (rigs, hydrants, hazards): above, else left, right,
    /// below; else above. `tip` is where the tip stands for each side.
    public static func free(tip: (PinSide) -> (x: Double, y: Double), wide: Double, long: Double, clearOf taken: [MapTap.Box]) -> PinSide {
        allCases.first { side in
            let at = tip(side)
            let box = side.box(x: at.x, y: at.y, wide: wide, long: long)
            return !taken.contains { abs(box.x - $0.x) < (box.width + $0.width) / 2 && abs(box.y - $0.y) < (box.height + $0.height) / 2 }
        } ?? .above
    }
}
