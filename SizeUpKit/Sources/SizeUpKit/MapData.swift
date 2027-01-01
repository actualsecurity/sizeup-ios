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
                now: @escaping () -> Date = Date.init) {
        (self.objects, self.files, self.ask, self.now) = (objects, files, features, now)
    }

    /// While the page is in front.
    public func follow() async {
        objects.askAll()
        askAfter = .distantPast
        while !Task.isCancelled {
            await step()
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

    /// Every five minutes; after a failure sooner, and what was last said stays.
    private func readFeatures() async {
        guard now() >= askAfter else { return }
        askAfter = now().addingTimeInterval(15)
        let asked = generation
        guard let said = try? await ask(), asked == generation else { return }
        askAfter = now().addingTimeInterval(300)
        if said != features { features = said }
    }

    /// Signed out: nothing is left, on the screen or on the phone.
    public func forget() {
        generation += 1
        features = nil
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

    /// The outlines of this view, from the phone's own files. None from far out, or when the hub has them switched off.
    public func outlines(in area: MapArea?, zoom: Double) async -> MapOutlines? {
        guard let area, let files, features?["map_outlines"] != false, zoom >= MapLookFile.shared.zooms.buildings - Self.early else { return nil }
        let shapes = await files.shapes(in: area)
        guard !shapes.isEmpty else { return nil }
        return MapOutlines(shapes: shapes, callBuildings: [], credit: await files.outlineCredit())
    }
}

extension MapArea {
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
