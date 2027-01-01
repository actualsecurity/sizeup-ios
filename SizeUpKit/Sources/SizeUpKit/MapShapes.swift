import Foundation

/// Outlines of what stands on the ground, as they will come from the hub: plain shapes. Without them the call's building
/// is picked from the streets' own tiles (`MapOutline`).
public struct MapOutlines: Hashable, Sendable {
    public typealias Shape = OutlineShape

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

extension MapFiles {
    /// The shapes in this box.
    public func shapes(in area: MapArea) -> [OutlineShape] { shapes(south: area.south, west: area.west, north: area.north, east: area.east) }
}

/// A building the department has site information on: one quiet mark, close in only. Apart from a call's own site points.
public struct MapSite: Hashable, Sendable, Identifiable {
    public let id, name: String
    public let point: Point

    public init(id: String, name: String, point: Point) { (self.id, self.name, self.point) = (id, name, point) }
}
