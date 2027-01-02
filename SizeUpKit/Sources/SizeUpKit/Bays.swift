import Foundation

/// Where the rigs in quarters are drawn: one row side by side like in their bays, noses out, just in front of their
/// firehouse's sign and never over it. Here and nowhere else. (A rig on its way or at a call is never set out like this:
/// it is where it is.)
public enum Bays {
    /// A rig in quarters, and how big it is drawn, in points.
    public struct Rig: Sendable {
        public let id: String
        public let width, length: Double

        public init(id: String, width: Double, length: Double) { (self.id, self.width, self.length) = (id, width, length) }
    }

    /// On the screen, from the middle of the sign: x to the east, y down. North is up.
    public struct Spot: Hashable, Sendable {
        public let x, y: Double
    }

    /// The middle of each, by id, with all noses to `heading` (the firehouse's `out`, degrees true; north where not
    /// known). In the order given, read from left to right, or from the top down. `clear` is kept between the sign's
    /// middle and the nearest tail.
    public static func place(_ rigs: [Rig], heading: Double?, clear: Double, gap: Double = 4) -> [String: Spot] {
        let turn = (heading ?? 0) * .pi / 180
        let out = (x: sin(turn), y: -cos(turn))
        var along = (x: -out.y, y: out.x)
        if along.x < -0.001 || abs(along.x) <= 0.001 && along.y < 0 { along = (-along.x, -along.y) }
        var spots: [String: Spot] = [:]
        var side = -(rigs.map(\.width).reduce(0, +) + gap * Double(rigs.count - 1)) / 2
        for rig in rigs {
            let across = side + rig.width / 2, far = clear + rig.length / 2
            spots[rig.id] = Spot(x: along.x * across + out.x * far, y: along.y * across + out.y * far)
            side += rig.width + gap
        }
        return spots
    }
}
