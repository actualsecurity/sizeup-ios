import Foundation

/// The road closures and notices in force now, for the map with no call (`GET /api/v1/map/roads`). Read by hand until the
/// spec is on the hub's main and the client is made from it.
public struct MapRoads: Hashable, Sendable {
    /// What can be drawn of a road item.
    public enum Shape: Hashable, Sendable {
        case lines([[Point]])
        /// The outer ring of each area; holes say nothing here.
        case areas([[Point]])
        case point(Point)
        /// No place for it: its street is named in a list, and nothing is drawn.
        case unplaced
    }

    public struct Road: Hashable, Sendable, Identifiable {
        public let id, road, text, crossFrom, crossTo: String
        public let until: Date?
        /// Only this is drawn or worded as closed.
        public let isClosed: Bool
        public let shape: Shape
        /// Where its sign goes.
        public let sign: Point?
    }

    public struct Notice: Hashable, Sendable, Identifiable {
        /// The incident's.
        public let id: String
        public let title, address, place: String
        public let until: Date?
        /// Nil: no confirmed spot, so it is listed by its address.
        public let point: Point?
    }

    /// A source of road closures, so that "not read" is told from "none".
    public struct Source: Hashable, Sendable, Identifiable {
        public let id, name: String
        public let checkedAt: Date?
        /// Read lately enough that its items are here.
        public let isCurrent: Bool
        /// It can list a closure: a village's notices cannot.
        public let canListClosures: Bool
    }

    /// Which roads were checked, in the hub's one sentence: shown with the list, an empty one too.
    let coverage: String?
    let sources: [Source]
    /// Nil: not known. Never "none".
    let closures: [Road]?
    /// Nil: they couldn't be read.
    let notices: [Notice]?
    let isPartial: Bool

    /// What is to be shown of it at `now`: a copy still on screen drops what has ended.
    public struct Shown: Hashable, Sendable {
        public let drawn: [Road]
        /// Closed, with no place to draw: "Also closed".
        public let alsoClosed: [Road]
        /// Lanes, ramps and the rest with no place to draw: never worded as closed.
        public let alsoAffected: [Road]
        public let notices, unplacedNotices: [Notice]
        /// To be shown whenever the list is, so that no items is "none listed", never "none". Nil when not known.
        public let coverage: String?
        public let sources: [Source]
        /// What the page says about the list itself; nil when it is whole.
        public let warning: String?
        /// Since when no newer list has come, to be said with it; nil while it is current, and when that isn't known.
        public let since: Date?
        /// A copy kept on the phone, with nothing to say when it was last confirmed: older than anything.
        public let isSavedCopy: Bool

        /// That what is here is a saved copy, or old, naming the closures: it is read away from their list. Nil while
        /// it is current. `written`: the time as the screen writes it.
        public func age(_ written: (Date) -> String) -> String? {
            isSavedCopy ? String(localized: "Road closures: saved copy") : since.map { String(localized: "Road closures as of \(written($0))") }
        }

        /// What is written above a call's map, where there is no list: that closures may be missing, and how old it is.
        public func note(_ written: (Date) -> String) -> String? {
            let words = [warning, age(written)].compactMap(\.self)
            return words.isEmpty ? nil : words.joined(separator: ". ")
        }
    }

    /// A closure not confirmed for this long is no longer drawn as closed: it is listed, with its time.
    static let closedFor: TimeInterval = 3600

    /// `oldSince`: when the hub last confirmed it, if not lately. (The page asks `MapObjects.roadsShown`, which knows.)
    func shown(at now: Date, oldSince: Date? = nil) -> Shown {
        let isOn = { (until: Date?) in until.map { $0 > now } ?? true }
        let roads = (closures ?? []).filter { isOn($0.until) }, up = (notices ?? []).filter { isOn($0.until) }
        var said: [String] = []
        if closures == nil {
            said = [notices == nil ? String(localized: "Road closures and notices not available") : String(localized: "Road closures not available")]
        } else {
            if notices == nil { said = [String(localized: "Notices not available")] }
            if isPartial || oldSince != nil { said.append(String(localized: "Road closures may not be complete")) }
        }
        let isTooOld = oldSince.map { now.timeIntervalSince($0) > Self.closedFor } ?? false
        let isDrawn = { (road: Road) in road.shape != .unplaced && !(isTooOld && road.isClosed) }
        return Shown(drawn: roads.filter(isDrawn),
                     alsoClosed: roads.filter { !isDrawn($0) && $0.isClosed },
                     alsoAffected: roads.filter { $0.shape == .unplaced && !$0.isClosed },
                     notices: up.filter { $0.point != nil }, unplacedNotices: up.filter { $0.point == nil },
                     coverage: closures == nil ? nil : coverage, sources: sources,
                     warning: said.isEmpty ? nil : said.joined(separator: ". "),
                     since: closures == nil || oldSince == .distantPast ? nil : oldSince,
                     isSavedCopy: closures != nil && oldSince == .distantPast)
    }

    public init(json: Data) throws {
        let said = try JSONDecoder().decode(Wire.self, from: json)
        closures = said.closures.map { $0.compactMap(\.value).map(\.item) }
        notices = said.notices.map { $0.compactMap(\.value).map(\.notice) }
        coverage = said.coverage
        sources = (said.sources ?? []).map {
            Source(id: $0.id ?? "", name: $0.name ?? "", checkedAt: $0.checked_at.map(Date.init(timeIntervalSince1970:)),
                   isCurrent: $0.current, canListClosures: $0.closures ?? false)
        }
        // (one this version couldn't read is missing from the list too)
        let isUnread = said.closures?.contains { $0.value == nil } == true || said.notices?.contains { $0.value == nil } == true
        isPartial = isUnread || (said.not_dated ?? 0) > 0 || said.local_checked == false || said.sources?.contains { !$0.current } == true
            || said.truncated?.isEmpty == false || said.failed?.contains { $0 != "notices" || said.notices != nil } == true
    }

    private struct Wire: Decodable {
        let closures: [Readable<WireRoad>]?
        let notices: [Readable<WireNotice>]?
        let not_dated: Int?
        let local_checked: Bool?
        let sources: [Source]?
        let truncated, failed: [String]?
        let coverage: String?

        struct Source: Decodable {
            let id, name: String?
            let checked_at: Double?
            let current: Bool
            let closures: Bool?
        }
    }

    private struct WireRoad: Decodable {
        let id, closure, text, road, on_map: String
        let cross_from, cross_to: String?
        let until, lat, lon: Double?
        let geometry: Geometry?

        var item: Road {
            Road(id: id, road: road, text: text, crossFrom: cross_from ?? "", crossTo: cross_to ?? "",
                 until: until.map(Date.init(timeIntervalSince1970:)), isClosed: closure == "full",
                 shape: on_map == "none" ? .unplaced : geometry?.shape ?? .unplaced, sign: on_map == "none" ? nil : Point(lat, lon))
        }
    }

    private struct WireNotice: Decodable {
        let incident_id, title, address, on_map: String
        let place: String?
        let until, lat, lon: Double?

        var notice: Notice {
            Notice(id: incident_id, title: title, address: address, place: place ?? "", until: until.map(Date.init(timeIntervalSince1970:)),
                   point: on_map == "none" ? nil : Point(lat, lon))
        }
    }

    /// GeoJSON, [lon, lat].
    private struct Geometry: Decodable {
        let type: String
        let coordinates: Nested

        var shape: Shape? {
            switch type {
            case "Point": coordinates.point.map(Shape.point)
            case "LineString": Self.drawn([coordinates.line], as: Shape.lines)
            case "MultiLineString": Self.drawn(coordinates.list.map(\.line), as: Shape.lines)
            case "Polygon": Self.drawn([coordinates.list.first?.line ?? []], as: Shape.areas)
            case "MultiPolygon": Self.drawn(coordinates.list.map { $0.list.first?.line ?? [] }, as: Shape.areas)
            default: nil
            }
        }

        private static func drawn(_ parts: [[Point]], as shape: ([[Point]]) -> Shape) -> Shape? {
            let parts = parts.filter { $0.count >= 2 }
            return parts.isEmpty ? nil : shape(parts)
        }
    }

    private indirect enum Nested: Decodable {
        case number(Double), items([Nested])

        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let number = try? value.decode(Double.self) { self = .number(number) } else { self = .items(try value.decode([Nested].self)) }
        }

        var list: [Nested] { if case .items(let items) = self { items } else { [] } }
        var point: Point? {
            guard list.count >= 2, case .number(let lon) = list[0], case .number(let lat) = list[1] else { return nil }
            return Point(latitude: lat, longitude: lon)
        }
        var line: [Point] { list.compactMap(\.point) }
    }
}

/// One item of a list, read by itself: one that can't be read never takes the others with it.
struct Readable<Value: Decodable>: Decodable {
    let value: Value?
    init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
}
