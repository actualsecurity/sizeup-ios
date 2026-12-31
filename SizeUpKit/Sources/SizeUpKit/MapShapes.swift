import Foundation

/// Outlines of what stands on the ground, as they will come from the hub: plain shapes. Without them the call's building
/// is picked from the streets' own tiles (`MapOutline`).
public struct MapOutlines: Hashable, Sendable {
    public struct Shape: Hashable, Sendable, Identifiable {
        public enum Kind: Hashable, Sendable { case building, driveway, parking, wall }

        public let id: String
        public let kind: Kind
        /// The outside first, any others are holes; closed by whoever draws it. A wall is one open line.
        public let rings: [[Point]]
        /// A building's house number; empty when it has none.
        public let number: String
        /// Where the number goes, when the hub says; else inside the outline.
        public let numberAt: Point?

        public init(id: String, kind: Kind, rings: [[Point]], number: String = "", numberAt: Point? = nil) {
            (self.id, self.kind, self.rings, self.number, self.numberAt) = (id, kind, rings, number, numberAt)
        }
    }

    public let shapes: [Shape]
    /// The call's buildings, by id, and never "the nearest one". Empty when not sure: then only the pin.
    public let callBuildings: [String]
    /// Whose they are, to be said on the map while they are drawn.
    public let credit: String

    public init(shapes: [Shape], callBuildings: [String], credit: String) {
        (self.shapes, self.callBuildings, self.credit) = (shapes, callBuildings, credit)
    }

    public var called: [Shape] { shapes.filter { $0.kind == .building && callBuildings.contains($0.id) } }
}
