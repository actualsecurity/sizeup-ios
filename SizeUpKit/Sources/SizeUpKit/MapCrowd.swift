import Foundation

/// Marks that lie on each other: one mark with a count, and a tap lists them. None is ever left out for another.
public enum MapStacks {
    /// Middles this near, in points, lie on each other.
    public static let near = 20.0

    public struct Spot: Sendable {
        public let id: String
        public let priority: Int
        public let x, y: Double
        /// Only spots of one group make a stack: hydrants with hydrants, never with a hazard or another point.
        public let group: Int
        /// Among those of one priority, the lowest is shown: of hydrants, the least hose.
        public let order: Double
        /// Never put away, and nothing is put away under it: a sign with the codes of rigs sent.
        public var isAlone = false
        public init(id: String, priority: Int, x: Double, y: Double, group: Int = 0, order: Double = 0) {
            (self.id, self.priority, self.x, self.y, self.group, self.order) = (id, priority, x, y, group, order)
        }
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

    /// A mark as it is stacked. Hydrants are in groups of their own, those out of service apart from the usable
    /// (a restricted one is usable), so that no sign that gives no water stands for one that does.
    public static func spot(_ id: String, _ rank: MapRank, isHazard: Bool = false, isPhoto: Bool = false, isOut: Bool = false,
                            order: Double = 0, x: Double, y: Double) -> Spot {
        let isHydrant = rank == .hydrant || rank == .nearestHydrant
        return Spot(id: id, priority: priority(rank, isHazard: isHazard, isPhoto: isPhoto), x: x, y: y, group: isHydrant ? (isOut ? 2 : 1) : 0,
                    order: order)
    }

    /// Where a rig's place comes from.
    public enum RigStand: Sendable { case live, old, estimated }

    /// A rig as it is stacked. One mark only for live ones standing at a call's scene, and for those the hub estimates at
    /// one spot: an old place never lies in a mark with another, so each says its own age. Of a stack the most urgent is
    /// the one drawn.
    public static func rig(_ id: String, _ stand: RigStand, isOnScene: Bool, isOut: Bool, x: Double, y: Double) -> Spot {
        var spot = Spot(id: id, priority: isOnScene ? 0 : isOut ? 2 : 1, x: x, y: y, group: stand == .estimated ? 1 : 0)
        spot.isAlone = stand == .old || stand == .live && !isOnScene
        return spot
    }

    /// Each stack's ids, the one shown first.
    public static func of(_ spots: [Spot]) -> [[String]] {
        var stacks: [(head: Spot, ids: [String])] = []
        for spot in spots.sorted(by: { ($0.priority, $0.order, $0.id) < ($1.priority, $1.order, $1.id) }) {
            if !spot.isAlone, let at = stacks.firstIndex(where: {
                !$0.head.isAlone && hypot($0.head.x - spot.x, $0.head.y - spot.y) < near && $0.head.group == spot.group
            }) {
                stacks[at].ids.append(spot.id)
            } else {
                stacks.append((spot, [spot.id]))
            }
        }
        return stacks.map(\.ids)
    }

    /// How far a sign moves from its place to stand beside the hydrant it lies on, clear of `taken`; not at all where
    /// it lies on none. The hydrant stays, with its length.
    public static func aside(_ sign: MapTap.Box, from hydrants: [MapTap.Box], clearOf taken: [MapTap.Box]) -> MapLabel.Move {
        guard let under = hydrants.first(where: { abs($0.x - sign.x) < ($0.width + sign.width) / 2 && abs($0.y - sign.y) < ($0.height + sign.height) / 2 })
        else { return .init() }
        let move = MapLabel.beside(under, width: sign.width, height: sign.height, clearOf: taken + hydrants)
        return .init(x: under.x + move.x - sign.x, y: under.y + move.y - sign.y)
    }

    /// What is written beside rigs only estimated to one spot: "E98 · L98", from three on "E98 +2".
    public static func codes(_ codes: [String]) -> String {
        codes.count > 2 ? "\(codes[0]) +\(codes.count - 1)" : codes.joined(separator: " · ")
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
    /// below; with none free, the side where it covers the least. `tip` is where the tip stands for each side.
    public static func free(tip: (PinSide) -> (x: Double, y: Double), wide: Double, long: Double, clearOf taken: [MapTap.Box]) -> PinSide {
        func covered(_ side: PinSide) -> Double {
            let at = tip(side)
            let box = side.box(x: at.x, y: at.y, wide: wide, long: long)
            return taken.reduce(0) { sum, other in
                let across = min(box.x + box.width / 2, other.x + other.width / 2) - max(box.x - box.width / 2, other.x - other.width / 2)
                let down = min(box.y + box.height / 2, other.y + other.height / 2) - max(box.y - box.height / 2, other.y - other.height / 2)
                return sum + max(0, across) * max(0, down)
            }
        }
        // (of sides that cover the same, the first)
        return allCases.map { ($0, covered($0)) }.min { $0.1 < $1.1 }?.0 ?? .above
    }
}
