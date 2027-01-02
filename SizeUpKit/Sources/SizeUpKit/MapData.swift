import Foundation
import Observation

/// What the Map page has beyond the calls and rigs: what it reads while in front (`MapObjects`), the files kept on the
/// phone (`MapFiles`), and which of it the hub has switched on. With a switch off there is nothing of it here.
@Observable @MainActor
public final class MapData {
    public let objects: MapObjects
    @ObservationIgnored public let files: MapFiles?
    /// As the hub last said; nil until it has.
    public private(set) var features: [String: Bool]?
    /// The last ask got no answer and nothing is known: the page says what it therefore doesn't have.
    public private(set) var isUnanswered = false
    /// Where the last word of the switches is kept, so that a start with no network knows what to say.
    @ObservationIgnored private let folder: URL?
    @ObservationIgnored private let ask: @Sendable () async throws -> [String: Bool]
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var askAfter = Date.distantPast
    /// Moves on at sign-out: an answer asked before is not taken.
    @ObservationIgnored private var generation = 0

    /// Farther out than this the page draws none of them. In zoom levels, a little before the style shows them.
    static let early = 0.3
    /// The most hydrants drawn at once: the ones nearest the middle.
    static let mostHydrants = 150

    public init(objects: MapObjects, files: MapFiles?, features: @escaping @Sendable () async throws -> [String: Bool],
                folder: URL? = nil, now: @escaping () -> Date = Date.init) {
        (self.objects, self.files, self.ask, self.now, self.folder) = (objects, files, features, now, folder)
        self.features = (try? kept?.read()) ?? nil
    }

    private var kept: KeptFile<[String: Bool]>? { folder.map { KeptFile($0.appending(path: "map-features.json")) } }

    /// While the page is in front.
    public func follow() async {
        objects.askAll()
        askAfter = .distantPast
        // (what is kept shows before the first answer, and with none)
        await objects.loadKept()
        while !Task.isCancelled {
            await step()
            try? await Task.sleep(for: .seconds(1))
        }
    }

    /// That the closures are missing, which is never the same as none; nil while some were read, or may still be.
    public var closuresMissing: String? {
        objects.roads == nil && (objects.isRoadsUnread || isUnanswered) ? String(localized: "Road closures not available") : nil
    }

    /// While a call's map is in front: the closures only, which it draws too.
    public func followClosures() async {
        objects.ask(.roads)
        await objects.loadKept()
        while !Task.isCancelled {
            await readFeatures()
            await objects.readDue(features: features, only: [.roads])
            try? await Task.sleep(for: .seconds(1))
        }
    }

    func step() async {
        await readFeatures()
        await objects.readDue(features: features)
    }

    /// The files' turn: at the start, on a change of network, and now and then.
    public func updateFiles() async {
        await readFeatures()
        guard let features, !Task.isCancelled else { return }
        await files?.update(features: features)
    }

    /// The files' turns, until cancelled: once the calls have loaded, so that one that has just come is known of; then
    /// when the network changes, and now and then (each is looked at once a day; what was put off goes on).
    public func keepFiles(changed: Bell, pause: Duration = .seconds(1), isReady: () -> Bool) async {
        while !isReady() {
            guard !Task.isCancelled else { return }
            try? await Task.sleep(for: pause)
        }
        while !Task.isCancelled {
            let heard = changed.rings
            await updateFiles()
            _ = await changed.wait(since: heard, upTo: .seconds(120))
        }
    }

    /// Every five minutes; after a failure sooner, and what was last said stays.
    private func readFeatures() async {
        guard now() >= askAfter else { return }
        askAfter = now().addingTimeInterval(15)
        let asked = generation
        let said = try? await ask()
        guard asked == generation else { return }
        guard let said else {
            isUnanswered = features == nil
            return
        }
        askAfter = now().addingTimeInterval(300)
        isUnanswered = false
        guard said != features else { return }
        features = said
        folder?.makeKept()
        try? kept?.write(said)
    }

    /// Signed out: nothing is left, on the screen or on the phone.
    public func forget() {
        generation += 1
        features = nil
        isUnanswered = false
        kept?.remove()
        askAfter = .distantPast
        objects.forget()
        if let files { Task { await files.forget() } }
    }

    /// The hydrants to draw in this view; none from far out.
    public func hydrants(in area: MapArea?, zoom: Double) -> [Hydrant] {
        guard let area, let all = objects.hydrants?.hydrants, zoom >= MapLookFile.shared.zooms.hydrantClass - Self.early else { return [] }
        let found = all.filter { area.holds($0.point) }
        guard found.count > Self.mostHydrants else { return found }
        let centre = area.centre
        return Array(found.sorted { centre.metres(to: $0.point) < centre.metres(to: $1.point) }.prefix(Self.mostHydrants))
    }

    /// Buildings with something to read.
    public var sites: [MapSite] {
        (objects.sites?.sites ?? []).map { MapSite(id: $0.id, name: String(localized: "Site information"), point: $0.point) }
    }

    /// A call's map is open: its surroundings' outlines are asked for first.
    public func fetchOutlines(around point: Point) async {
        guard features?["map_outlines"] == true else { return }
        await files?.fetch(around: MapArea(around: point))
    }

    /// The outlines of this view, from the phone's own files. None from far out, or when the hub has them switched off.
    /// `lit`: the call's buildings, on a call's map.
    public func outlines(in area: MapArea?, zoom: Double, lit: [String] = []) async -> MapOutlines? {
        guard let area, let files, features?["map_outlines"] != false, zoom >= MapLookFile.shared.zooms.buildings - Self.early else { return nil }
        let shapes = await files.shapes(in: area)
        guard !shapes.isEmpty else { return nil }
        return MapOutlines(shapes: shapes, callBuildings: lit, credit: await files.outlineCredit())
    }
}

extension MapArea {
    /// The few streets around a call: what its building's outline is looked for in.
    public init(around point: Point) {
        self.init(south: point.latitude - 0.003, west: point.longitude - 0.004, north: point.latitude + 0.003, east: point.longitude + 0.004)
    }

    func holds(_ point: Point) -> Bool { (south...north).contains(point.latitude) && (west...east).contains(point.longitude) }
}

extension MapClosure {
    public init(_ road: MapRoads.Road) {
        let shape: Shape = switch road.shape {
        case .lines(let lines): .lines(lines)
        case .areas(let rings): .area(rings.map { [$0] })
        case .point(let point): .point(point)
        case .unplaced: .unplaced
        }
        self.init(id: road.id, street: road.road, words: road.text, isFull: road.isClosed, shape: shape)
    }
}

extension MapClosure {
    /// As a tap says it on a call's map, which has no card of its own: closed only when fully, then what the list says,
    /// and how old it is when it isn't current. `until` and `age` are written by the screen.
    public init(_ road: MapRoads.Road, until: String?, age: String?) {
        self.init(road)
        let cross = [road.crossFrom, road.crossTo].filter { !$0.isEmpty }.joined(separator: " – ")
        words = [road.isClosed ? String(localized: "Closed") : "", road.text, cross, until ?? "", age ?? ""]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

extension MapLayers {
    /// The exits, mileposts and poles in this view, for the map with no call: where the hub has a milepost, its own
    /// gives way to it. `isDrawn`: whether the map shows that one from where it is looked at.
    public func marks(in area: MapArea, groups: Set<Group>, hub: [HubLayer] = [], isDrawn: (Mark) -> Bool) -> [Mark] {
        var theirs: [Mark] = []
        for layer in hub {
            let kind: Kind = switch layer.key {
            case .railPoles: .pole
            case .railMileposts: .railMilepost
            case .highwayMileposts: .highwayMilepost
            }
            theirs += layer.spots.filter { area.holds(Point(latitude: $0.latitude, longitude: $0.longitude)) }.map {
                Mark(kind: kind, point: Point(latitude: $0.latitude, longitude: $0.longitude), label: $0.label, route: $0.route,
                     isTenth: $0.kind == "tenth")
            }
        }
        let ours = marks.filter { mark in
            area.holds(mark.point) && !((mark.kind == .railMilepost || mark.kind == .highwayMilepost)
                && theirs.contains { $0.kind == mark.kind && mark.point.metres(to: $0.point) <= Self.same })
        }
        let found = (ours + theirs).filter { groups.contains($0.kind.group) && isDrawn($0) }
        // (never a screenful of posts: the nearest the middle)
        let centre = area.centre
        return Array(found.sorted { centre.metres(to: $0.point) < centre.metres(to: $1.point) }.prefix(100))
    }
}
