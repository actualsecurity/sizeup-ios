import Foundation
import SizeUpAPI

/// Where a unit is, as the console's map has it: a fix from the rig, or an estimate from its status.
public struct RigPlace: Hashable, Sendable {
    public let id, name: String
    public let point: Point
    public let isLive: Bool
    /// When a live fix was true, by the hub's clock.
    public let at: Date?
    public let isStale: Bool
    /// Degrees true.
    public let heading: Double?
    /// Live and responding or returning: fire engine red.
    public var isRun = false
    /// Where to draw it, when not at `point`: on the street, not in the building its phone is in. For drawing only:
    /// whatever decides from a place reads `point`.
    public var spot: DrawnSpot?

    public init(id: String, name: String, point: Point, isLive: Bool, at: Date?, isStale: Bool, heading: Double?) {
        (self.id, self.name, self.point, self.isLive, self.at, self.isStale, self.heading) = (id, name, point, isLive, at, isStale, heading)
    }

    init(_ place: Components.Schemas.RigPlace) {
        self.init(id: place.unitId, name: place.name, point: Point(latitude: place.lat, longitude: place.lon), isLive: place.live,
                  at: place.at.map(Date.init(timeIntervalSince1970:)), isStale: place.stale, heading: place.heading)
        isRun = place.run ?? false
        spot = place.spot.flatMap(DrawnSpot.init)
    }

    /// A live place older than this is stale, as on the console: also when it is the app that hasn't heard.
    static let staleAfter: TimeInterval = 60
}

/// Where the hub says to draw a live place, and which way the street runs there.
public struct DrawnSpot: Hashable, Sendable {
    public let point: Point
    public let heading: Double
    /// The street on from `point`, while it moves: to glide along between places.
    public var ahead: [Point] = []

    public init(point: Point, heading: Double, ahead: [Point] = []) { (self.point, self.heading, self.ahead) = (point, heading, ahead) }

    /// Nil for one this version can't read: then it is drawn where it was reported.
    init?(_ said: Components.Schemas.RigSpot) {
        guard said.ll.count == 2 else { return nil }
        let ahead = (said.ahead ?? []).compactMap { $0.count == 2 ? Point(latitude: $0[1], longitude: $0[0]) : nil }
        self.init(point: Point(latitude: said.ll[1], longitude: said.ll[0]), heading: said.heading, ahead: ahead)
    }
}

/// A person on their way to a firehouse for a rig (#1380). Not a unit, and no part of any time or count. One who is at
/// the firehouse has no place, and is left out here.
public struct RigPerson: Hashable, Sendable, Identifiable {
    public let id, name, rig: String
    public let call: SizeUp.ID
    public let point: Point
    public let isStale: Bool
    /// Where to draw them, when not at `point`.
    public var spot: DrawnSpot?
    public var drawn: Point { spot?.point ?? point }
    /// Who they are, for what is written after the name. Nil only where made by hand.
    public private(set) var member: Member?
    /// Their unit is a chief officer's: the screen's to say, which has the board.
    public var isChief = false

    /// The name, unit, rank and qualifications in a line, and the same as it is read out.
    public var written: String { member?.written(isChief: isChief) ?? name }
    public var spoken: String { member?.spoken(isChief: isChief, callsign: false) ?? name }

    public init(id: String, name: String, rig: String, call: SizeUp.ID, point: Point, isStale: Bool) {
        (self.id, self.name, self.rig, self.call, self.point, self.isStale) = (id, name, rig, call, point, isStale)
    }

    init?(_ person: Components.Schemas.RigPerson) {
        guard person.state == "on_way", let latitude = person.lat, let longitude = person.lon else { return nil }
        self.init(id: person.person.id, name: person.person.name, rig: person.rig.name, call: person.incidentId,
                  point: Point(latitude: latitude, longitude: longitude), isStale: person.stale)
        member = Member(person.person)
        spot = person.spot.flatMap(DrawnSpot.init)
    }
}

/// One mark on a call's map: a rig of the call, or several estimated at one spot.
public struct RigMark: Hashable, Sendable, Identifiable {
    public enum Sureness: Hashable, Sendable {
        case live
        /// The rig's own word, but old.
        case stale(minutes: Int)
        /// Nothing from the rig: worked out from its status.
        case estimated
    }

    /// The units' ids: the same rigs keep their mark while they move.
    public let id: String
    public let names: [String]
    /// Where it is: what `away` is measured from.
    public let point: Point
    /// Where the map draws it.
    public var drawn: Point
    /// The street on from `drawn`, while it moves.
    public var ahead: [Point] = []
    public let sureness: Sureness
    public let heading: Double?
    /// Live and responding or returning.
    public var isRun = false
    /// Not there yet: the map makes room for it.
    public let isComing: Bool
    /// From the call, in metres.
    public let away: Double

    /// Its unit in the list; of several at one spot, the first's. Exactly that id: "12" is not "1".
    public func unit<Unit: Identifiable>(among units: [Unit]) -> Unit? where Unit.ID == String {
        let first = id.split(separator: "+").first.map(String.init)
        return units.first { $0.id == first }
    }

    /// The rigs of this call that are still on it, the nearest first. `now` is the hub's clock.
    public static func marks(of places: [RigPlace], on call: SizeUp, now: Date) -> [RigMark] {
        guard let scene = call.point else { return [] }
        var marks: [RigMark] = [], estimated: [Point: [(RigPlace, Bool)]] = [:]
        for unit in call.units where unit.progress != .clear {
            guard let place = places.first(where: { $0.id == unit.id }) else { continue }
            let isComing = unit.progress != .onScene
            guard place.isLive else {
                estimated[place.point, default: []].append((place, isComing))
                continue
            }
            let age = place.at.map { max(0, now.timeIntervalSince($0)) } ?? 0
            let sureness: Sureness = place.isStale || age > RigPlace.staleAfter ? .stale(minutes: max(1, Int(age / 60))) : .live
            // (along the street where the hub drew it on one, else as the rig says; with neither it stands upright)
            let heading = place.spot?.heading ?? place.heading
            marks.append(RigMark(id: place.id, names: [place.name], point: place.point, drawn: place.spot?.point ?? place.point, sureness: sureness,
                                 heading: sureness == .live ? heading : nil, isRun: sureness == .live && place.isRun, isComing: isComing,
                                 away: place.point.metres(to: scene)))
            marks[marks.count - 1].ahead = place.spot?.ahead ?? []
        }
        for (point, here) in estimated {
            let here = here.sorted { $0.0.name < $1.0.name }
            marks.append(RigMark(id: here.map(\.0.id).joined(separator: "+"), names: here.map(\.0.name), point: point, drawn: point, sureness: .estimated,
                                 heading: nil, isComing: here.contains { $0.1 }, away: point.metres(to: scene)))
        }
        return marks.sorted { ($0.away, $0.id) < ($1.away, $1.id) }
    }
}

extension Point {
    /// Over a town the earth is flat enough.
    func metres(to other: Point) -> Double {
        let degree = 111_320.0
        let north = (other.latitude - latitude) * degree
        let east = (other.longitude - longitude) * degree * cos(latitude * .pi / 180)
        return (north * north + east * east).squareRoot()
    }
}
