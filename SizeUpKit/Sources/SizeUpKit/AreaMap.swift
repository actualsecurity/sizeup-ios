import Foundation

/// What the Map page shows, out of what the rest of the app already shows. Plain values, for the view that draws them.
public struct AreaMap: Hashable, Sendable {
    public struct Call: Hashable, Sendable, Identifiable {
        public let id: SizeUp.ID
        public let kind, address: String
        /// What is said under the type: "Gas leak".
        public let detail: String
        public let point: Point
        public let isOurs, isEmergency: Bool
    }

    /// A rig away from a firehouse. One in quarters is listed under its firehouse instead.
    public struct Rig: Hashable, Sendable, Identifiable {
        /// As the console's map has it.
        public let place: RigPlace
        public let sureness: RigMark.Sureness
        /// As the list of units has it: its own word for what it is doing.
        public let status: String
        /// The open call it is on, when it is one this map shows.
        public let call: SizeUp.ID?
        /// Still on the way to that call.
        public let isGoing: Bool
        /// Where to draw it, when not at `point`.
        public var drawn: Point? = nil
        /// Live and responding or returning.
        public var isRun = false
        /// The vehicle it is drawn as.
        public var vehicle = VehicleKind.other
        /// The firehouse it is sent from, while nothing live says where it is and the estimate is still there: then it
        /// is written beside that sign and listed on its card, not drawn. A rig with a live place is always drawn.
        public var house: String? = nil
        /// On a call, with a status that was worked out, not said: never shown as a firm one.
        public var isUnconfirmed = false
        /// The status as its card says it, in the words of the call's page.
        public var said: String { isUnconfirmed && !status.isEmpty ? "\(status) · not confirmed" : status }
        /// Its name and that, as the sign it is written beside is read out.
        public var namedSaid: String { [name, said].filter { !$0.isEmpty }.joined(separator: " · ") }

        public var id: String { place.id }
        public var name: String { place.name }
        public var point: Point { place.point }
        /// Along the street where the hub drew it on one, else as the rig says; with neither it stands upright.
        public var heading: Double? { sureness == .live ? place.spot?.heading ?? place.heading : nil }
        /// The street on from where it is drawn, while it moves.
        public var ahead: [Point] { place.spot?.ahead ?? [] }
    }

    /// A rig that is in quarters, as its firehouse lists it.
    public struct Quartered: Hashable, Sendable, Identifiable {
        public let id, name, status: String
        public let isOutOfService: Bool
        /// A rig in quarters is where it belongs, however that is known: only an old live place is still said.
        public let sureness: RigMark.Sureness
        public var vehicle = VehicleKind.other
    }

    public struct Station: Hashable, Sendable, Identifiable {
        public let id, name: String
        public let point: Point
        public let rigs: [Quartered]
        /// The way their noses point, degrees true; nil where not known.
        public var out: Double? = nil

        /// The count on its sign: the rigs in quarters that can be sent. Those out of service are seen close in and on
        /// the card.
        public var ready: Int { rigs.count { !$0.isOutOfService } }

        /// Whether its row of rigs is drawn, from `zooms.detail` in. (A card is for one thing, so one row at a time.)
        public func hasRow(isPicked: Bool, _ when: MapLookFile.RigsInQuarters) -> Bool { !rigs.isEmpty && (when == .always || isPicked) }

        /// Both counts, as VoiceOver says them; nothing with no rig in quarters.
        public var counts: String {
            let (ready, gone) = (ready, rigs.count - ready)
            let here = switch ready {
            case 0: gone == 0 ? "" : String(localized: "No rigs to send")
            case 1: String(localized: "1 rig in quarters")
            default: String(localized: "\(ready) rigs in quarters")
            }
            return gone == 0 ? here : String(localized: "\(here), \(gone) out of service")
        }
    }

    public let calls: [Call]
    public var rigs: [Rig]
    public var firehouses: [Station]
    /// On their way for a call shown here, as that call's map shows them.
    public var people: [RigPerson]

    /// A rig this close to a firehouse, and on no call, is in quarters. In metres.
    private static let inQuarters = 100.0

    /// `now` is the hub's clock.
    public init(calls: [SizeUp], units: [SizeUpKit.Rig], places: [RigPlace], firehouses: [Firehouse], people: [RigPerson], now: Date) {
        let open = calls.filter { $0.isOpen && !$0.isNotice && $0.point != nil }
        self.calls = open.compactMap { call in
            call.point.map { Call(id: call.id, kind: call.kind, address: call.address, detail: call.detail, point: $0, isOurs: call.isOurs, isEmergency: call.isEmergency) }
        }
        var rigs: [Rig] = [], quartered: [String: [Quartered]] = [:]
        for place in places {
            let unit = units.first { $0.id == place.id }
            // (on the list of units as one of ours, or on a call shown here: nothing else is shown anywhere)
            let on = open.first { call in call.units.contains { $0.id == place.id && $0.progress != .clear } }
            guard unit?.isOurs == true || on != nil else { continue }
            let sureness = Self.sureness(of: place, now: now)
            let status = unit?.status ?? ""
            let isOnACall = on != nil || unit.map { if case .onCall = $0.state { true } else { false } } == true
            // (one that is driving is drawn where it is, past a firehouse or pulling out of one)
            let isMoving = sureness == .live && (place.isRun || place.spot?.ahead.isEmpty == false)
            let near = firehouses.map { ($0, $0.point.metres(to: place.point)) }.filter { $0.1 <= Self.inQuarters }.sorted { $0.1 < $1.1 }.map(\.0)
            let own = near.first { $0.units.contains(place.id) }
            if !isOnACall, !isMoving, let unit, let house = own ?? near.first {
                quartered[house.id, default: []].append(Quartered(id: unit.id, name: unit.name, status: status,
                                                                 isOutOfService: unit.state == .outOfService, sureness: sureness,
                                                                 vehicle: VehicleKind(kind: unit.kind, name: unit.name)))
                continue
            }
            let isGoing = on?.units.first { $0.id == place.id }.map { $0.progress != .onScene } ?? false
            let house = isGoing && !place.isLive ? own?.id : nil
            rigs.append(Rig(place: place, sureness: sureness, status: status, call: on?.id, isGoing: isGoing,
                            drawn: place.spot?.point, isRun: sureness == .live && place.isRun,
                            vehicle: VehicleKind(kind: unit?.kind ?? "", name: place.name), house: house,
                            isUnconfirmed: on?.units.first { $0.id == place.id }?.isUnconfirmed ?? false))
        }
        self.rigs = rigs.sorted { $0.id < $1.id }
        // (in the department's own order, as the list of units comes: never by status or name)
        let order = Dictionary(units.enumerated().map { ($1.id, $0) }) { first, _ in first }
        self.firehouses = firehouses.map { house in
            Station(id: house.id, name: house.name, point: house.point,
                    rigs: (quartered[house.id] ?? []).sorted { order[$0.id, default: 0] < order[$1.id, default: 0] }, out: house.out)
        }
        let shown = Set(open.map(\.id))
        self.people = people.filter { shown.contains($0.call) }
    }

    /// The rigs written beside this firehouse's sign and listed on its card.
    public func sent(from house: Station.ID) -> [Rig] { rigs.filter { $0.house == house } }

    /// The same rule as on a call's map: an old place never looks live.
    static func sureness(of place: RigPlace, now: Date) -> RigMark.Sureness {
        guard place.isLive else { return .estimated }
        let age = place.at.map { max(0, now.timeIntervalSince($0)) } ?? 0
        return place.isStale || age > RigPlace.staleAfter ? .stale(minutes: max(1, Int(age / 60))) : .live
    }
}

/// A box on the ground.
public struct MapArea: Hashable, Sendable {
    public let south, west, north, east: Double

    public init(south: Double, west: Double, north: Double, east: Double) {
        (self.south, self.west, self.north, self.east) = (south, west, north, east)
    }

    /// Around these points, never closer in than a few streets. Nil with none.
    public init?(around points: [Point]) {
        guard let first = points.first else { return nil }
        var (south, west, north, east) = (first.latitude, first.longitude, first.latitude, first.longitude)
        for point in points {
            (south, north) = (min(south, point.latitude), max(north, point.latitude))
            (west, east) = (min(west, point.longitude), max(east, point.longitude))
        }
        let least = 0.004
        let (up, across) = (max(0, least - (north - south)) / 2, max(0, least - (east - west)) / 2)
        self.init(south: south - up, west: west - across, north: north + up, east: east + across)
    }

    public var centre: Point { Point(latitude: (south + north) / 2, longitude: (west + east) / 2) }
}

/// A view for the map's camera. It is moved only when `turn` goes up: otherwise it stays where it is, where the
/// person put it too.
public struct MapFrame: Hashable, Sendable {
    public let area: MapArea
    public let turn: Int

    public init(area: MapArea, turn: Int) { (self.area, self.turn) = (area, turn) }
}

/// Where the Map page's camera goes, and when.
public struct MapFraming: Hashable, Sendable {
    public private(set) var frame: MapFrame?
    /// The person moved the map, or asked for where they are.
    public private(set) var isTheirs = false
    /// What the last view was made to show.
    private var shown: Set<String> = []
    /// Our calls already brought into view.
    private var seen: Set<SizeUp.ID> = []

    /// A rig farther off than this from its call is left off the view, as on the call's map. In metres.
    private static let farthest = 8000.0

    public init() {}

    /// Framed anew for other calls and rigs, not at every move of one. A view the person chose stays, until a call of
    /// ours that they haven't been shown comes in.
    public mutating func see(_ map: AreaMap) {
        let ours = Set(map.calls.filter(\.isOurs).map(\.id))
        let isNew = !ours.isSubset(of: seen)
        seen.formUnion(ours)
        if isNew { isTheirs = false }
        let (points, subject) = Self.view(of: map)
        guard !isTheirs, frame == nil || subject != shown else { return }
        go(to: points, showing: subject)
    }

    public mutating func moved() { isTheirs = true }

    /// The button back.
    public mutating func back(_ map: AreaMap) {
        isTheirs = false
        let (points, subject) = Self.view(of: map)
        go(to: points, showing: subject)
    }

    /// To where the phone is, and there it stays.
    public mutating func to(_ me: Point) {
        guard let area = MapArea(around: [me]) else { return }
        isTheirs = true
        frame = MapFrame(area: area, turn: (frame?.turn ?? 0) + 1)
    }

    private mutating func go(to points: [Point], showing subject: Set<String>) {
        guard let area = MapArea(around: points) else { return }
        shown = subject
        frame = MapFrame(area: area, turn: (frame?.turn ?? 0) + 1)
    }

    /// With a call of ours, it and the rigs going to it; else our area.
    private static func view(of map: AreaMap) -> ([Point], Set<String>) {
        let ours = map.calls.filter(\.isOurs)
        guard !ours.isEmpty else {
            let houses = map.firehouses.map(\.point)
            let points = houses.isEmpty ? map.calls.map(\.point) : houses
            return (points, ["area \(points.count)"])
        }
        let going = map.rigs.filter { rig in
            rig.isGoing && ours.contains { $0.id == rig.call && $0.point.metres(to: rig.point) <= farthest }
        }
        return (ours.map(\.point) + going.map(\.point), Set(ours.map { "call \($0.id)" } + going.map { "rig \($0.id)" }))
    }
}

/// What was tapped on the map.
public enum MapPick: Hashable, Sendable {
    case call(SizeUp.ID)
    case rig(String)
    /// Rigs lying together where they were tapped.
    case rigs([String])
    /// Other marks lying on each other, each written out.
    case several([String])
    case firehouse(String)
    case hydrant(Hydrant.ID)
    case layer(MapLayers.Mark)
    case closure(String)
    case person(String)
    /// A building with site information, by its id.
    case site(String)
}
