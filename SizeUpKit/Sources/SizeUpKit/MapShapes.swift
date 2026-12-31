import Foundation

/// Outlines of what stands on the ground, as they will come from the hub: plain shapes. Without them the call's building
/// is picked from the streets' own tiles (`MapOutline`).
public struct MapOutlines: Hashable, Sendable {
    public struct Shape: Hashable, Sendable, Identifiable {
        public enum Kind: Hashable, Sendable { case building, driveway, parking, wall }

        public let id: String
        public let kind: Kind
        /// Closed by whoever draws it; a wall is one open line.
        public let rings: [[Point]]
        /// A building's house number; empty when it has none.
        public let number: String

        public init(id: String, kind: Kind, rings: [[Point]], number: String = "") {
            (self.id, self.kind, self.rings, self.number) = (id, kind, rings, number)
        }
    }

    public let shapes: [Shape]
    /// The call's building, by id, and never "the nearest one". Nil: none is outlined.
    public let callBuilding: String?
    /// Whose they are, to be said on the map while they are drawn.
    public let credit: String

    public init(shapes: [Shape], callBuilding: String?, credit: String) {
        (self.shapes, self.callBuilding, self.credit) = (shapes, callBuilding, credit)
    }

    public var call: Shape? { shapes.first { $0.id == callBuilding && $0.kind == .building } }
}
