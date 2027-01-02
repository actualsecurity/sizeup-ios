import Foundation
import SizeUpAPI

/// One of our firehouses: where someone can be on duty.
public struct Firehouse: Hashable, Sendable, Identifiable {
    public let id, name: String
    public let point: Point
    /// The way its rigs' noses point in quarters, degrees true; nil where not known.
    public let out: Double?
    /// The units whose home it is; empty where not known.
    public let units: Set<String>

    init(id: String, name: String, point: Point, out: Double? = nil, units: Set<String> = []) {
        (self.id, self.name, self.point, self.out, self.units) = (id, name, point, out, units)
    }

    init(_ site: Components.Schemas.DutySite) { self.init(id: site.id, name: site.name, point: Point(latitude: site.lat, longitude: site.lon)) }
}

/// Where the phone is. It never leaves it: only the firehouse the person picks is sent.
public struct Here: Hashable, Sendable {
    public let point: Point
    /// How far off that can be, in metres.
    public let accuracy: Double

    public init(point: Point, accuracy: Double) { (self.point, self.accuracy) = (point, accuracy) }

    /// iOS may give only the neighbourhood: no use among firehouses.
    var isGood: Bool { accuracy <= 150 }

    /// In metres. Over a town the earth is flat enough.
    func distance(to other: Point) -> Double {
        let metres = 111_320.0
        let north = (other.latitude - point.latitude) * metres
        let east = (other.longitude - point.longitude) * metres * cos(point.latitude * .pi / 180)
        return (north * north + east * east).squareRoot()
    }
}

extension [Firehouse] {
    /// The nearest first; in the hub's order when the phone doesn't know where it is.
    public func nearest(to here: Here?) -> [Firehouse] {
        guard let here, here.isGood else { return self }
        return sorted { here.distance(to: $0.point) < here.distance(to: $1.point) }
    }

    /// The one the person is at. Nil when they are at none, or that can't be told: a wrong place on the list is worse than none.
    public func firehouse(at here: Here?) -> Firehouse? {
        guard let here, here.isGood else { return nil }
        let near = nearest(to: here), distances = near.map { here.distance(to: $0.point) }
        guard let first = distances.first, first <= 200 else { return nil }
        // (two of them close together, and it could be either)
        if distances.count > 1, distances[1] - first <= here.accuracy { return nil }
        return near[0]
    }
}
