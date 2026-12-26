import Foundation

/// The map layers that don't change from one call to the next, built into the app so that they show with no signal:
/// highway exits and mileposts, and the railroad with its track numbers and mileposts. Made by Tools/map-layers.py.
/// With them go the hub's own (`HubLayer`): pole numbers, and its mileposts where both have one.
public struct MapLayers: Sendable {
    public enum Group: String, CaseIterable, Sendable { case railroad, highway }

    public enum Kind: Hashable, Sendable {
        case exit, highwayMilepost, railMilepost, track, pole
        public var group: Group { self == .exit || self == .highwayMilepost ? .highway : .railroad }
    }

    public struct Mark: Hashable, Sendable {
        public let kind: Kind
        public let point: Point
        /// The exit, the mile or the track's number.
        public let label: String
        /// The highway of an exit or a milepost, "I-95"; empty when not known.
        public let route: String
        /// A tenth of a mile, between the mileposts.
        public var isTenth = false
    }

    /// The nearest milepost or exit to a call that is on a highway or by the tracks, when it is really near.
    public struct Nearest: Hashable, Sendable {
        public let mark: Mark
        public let metres: Double
    }

    /// What the layers have for one call.
    public struct Around: Hashable, Sendable {
        /// The groups with anything near enough to draw: only these can be turned on.
        public let offered: [Group]
        /// The groups that show by themselves: the call is on or beside that highway, or beside the railroad.
        public let mattering: Set<Group>
        public let marks: [Mark]
        /// At most one of each kind that is written, the nearest first.
        public let nearest: [Nearest]
        /// Whose the hub's points among `marks` are.
        public var credits: [String] = []

        public static let nothing = Around(offered: [], mattering: [], marks: [], nearest: [])

        /// `chosen`: what the person picked, which stands; without a pick a group shows when it matters.
        public func isShown(_ group: Group, chosen: Bool?) -> Bool { offered.contains(group) && (chosen ?? mattering.contains(group)) }
    }

    struct Line: Sendable {
        let group: Group
        let label: String
        let points: [Point]
        let south, north, west, east: Double

        init(group: Group, label: String, points: [Point]) {
            (self.group, self.label, self.points) = (group, label, points)
            (south, north) = (points.map(\.latitude).min() ?? 0, points.map(\.latitude).max() ?? 0)
            (west, east) = (points.map(\.longitude).min() ?? 0, points.map(\.longitude).max() ?? 0)
        }
    }

    public let credit: String
    /// The day of OpenStreetMap's data: "2026-01-31".
    public let date: String
    let lines: [Line]
    let marks: [Mark]

    // The limits, in metres.
    /// A group shows by itself when the call is this near its highway or tracks.
    static let beside: [Group: Double] = [.highway: 75, .railroad: 150]
    /// The nearest milepost or exit is written on the call only when the call is this near.
    static let on: [Group: Double] = [.highway: 50, .railroad: 75]
    /// ... and it is this near.
    static let reallyNear: [Kind: Double] = [.exit: 500, .highwayMilepost: 300, .railMilepost: 400, .pole: 150]
    /// What is drawn is this near.
    static let drawn = 2000.0
    /// A track's number is put on a track this near.
    static let numbered = 100.0
    /// A built-in milepost gives way to the hub's when the hub has one this near it.
    static let same = 1000.0

    public struct Unreadable: Error {}

    public init(data: Data) throws {
        var bytes = Bytes(data: data)
        guard try bytes.take(5).elementsEqual("SZML\u{1}".utf8) else { throw Unreadable() }
        credit = try bytes.text()
        date = try bytes.text()
        var lines: [Line] = [], marks: [Mark] = []
        for _ in 0..<(try bytes.number(UInt32.self)) {
            let group: Group = try bytes.number(UInt8.self) == 0 ? .highway : .railroad
            let label = try bytes.text()
            let count = Int(try bytes.number(UInt16.self))
            var north = Int(try bytes.number(Int32.self)), east = Int(try bytes.number(Int32.self))
            var points = [Point(latitude: Double(north) / 1e5, longitude: Double(east) / 1e5)]
            points.reserveCapacity(count)
            for _ in 1..<max(count, 1) {
                north += Int(try bytes.number(Int16.self))
                east += Int(try bytes.number(Int16.self))
                points.append(Point(latitude: Double(north) / 1e5, longitude: Double(east) / 1e5))
            }
            lines.append(Line(group: group, label: label, points: points))
        }
        for _ in 0..<(try bytes.number(UInt32.self)) {
            let code = try bytes.number(UInt8.self)
            let point = Point(latitude: Double(try bytes.number(Int32.self)) / 1e5, longitude: Double(try bytes.number(Int32.self)) / 1e5)
            let label = try bytes.text(), route = try bytes.text()
            // (a kind a later file may have)
            guard code < 3 else { continue }
            marks.append(Mark(kind: [.exit, .highwayMilepost, .railMilepost][Int(code)], point: point, label: label, route: route))
        }
        (self.lines, self.marks) = (lines, marks)
    }

    /// The app's own copy. Read once, off the main thread, when first asked for; nil if it can't be read.
    public static let builtIn: Task<MapLayers?, Never> = Task.detached(priority: .userInitiated) {
        guard let file = Bundle.module.url(forResource: "maplayers", withExtension: "bin"),
              let data = try? Data(contentsOf: file) else { return nil }
        return try? MapLayers(data: data)
    }

    public func around(_ call: Point, hub: [HubLayer] = []) -> Around {
        let flat = Flat(call)
        // (a box first: there are tens of thousands of lines)
        let (north, east) = (Self.drawn / flat.north, Self.drawn / flat.east)
        let near = lines.filter {
            $0.north >= call.latitude - north && $0.south <= call.latitude + north && $0.east >= call.longitude - east && $0.west <= call.longitude + east
        }
        var away: [Group: Double] = [:]
        var tracks: [String: (metres: Double, line: Line, at: Int, point: (Double, Double))] = [:]
        for line in near {
            let closest = flat.closest(on: line.points)
            away[line.group] = min(away[line.group] ?? .infinity, closest.metres)
            guard line.group == .railroad, !line.label.isEmpty, closest.metres <= Self.numbered,
                  closest.metres < tracks[line.label]?.metres ?? .infinity else { continue }
            tracks[line.label] = (closest.metres, line, closest.at, closest.point)
        }
        func isNear(_ point: Point) -> Bool { abs(point.latitude - call.latitude) <= north && abs(point.longitude - call.longitude) <= east }
        var theirs: [Mark] = [], credits: [String] = []
        for layer in hub {
            let kind: Kind = switch layer.key {
            case .railPoles: .pole
            case .railMileposts: .railMilepost
            case .highwayMileposts: .highwayMilepost
            }
            var new: [Mark] = []
            for spot in layer.spots {
                let point = Point(latitude: spot.latitude, longitude: spot.longitude)
                guard isNear(point), flat.distance(to: point) <= Self.drawn else { continue }
                // (one for both carriageways: which side a call is on is not known)
                if !spot.route.isEmpty, new.contains(where: { $0.label == spot.label && $0.route == spot.route && Flat($0.point).distance(to: point) < 100 }) { continue }
                new.append(Mark(kind: kind, point: point, label: spot.label, route: spot.route, isTenth: spot.kind == "tenth"))
            }
            theirs += new
            if !new.isEmpty, !credits.contains(layer.credit) { credits.append(layer.credit) }
        }
        let ours = marks.filter { mark in
            isNear(mark.point) && !((mark.kind == .railMilepost || mark.kind == .highwayMilepost)
                && theirs.contains { $0.kind == mark.kind && Flat(mark.point).distance(to: $0.point) <= Self.same })
        }
        var found = (ours + theirs).map { Nearest(mark: $0, metres: flat.distance(to: $0.point)) }
            .filter { $0.metres <= Self.drawn }
        let written: [Kind] = [.pole, .railMilepost, .exit, .highwayMilepost]
        let nearest = written.compactMap { kind -> Nearest? in
            guard away[kind.group] ?? .infinity <= Self.on[kind.group]!,
                  // (an exit or a highway milepost, whichever is nearer: one line for a road)
                  let best = found.filter({ $0.mark.kind == kind && $0.metres <= Self.reallyNear[kind]! }).min(by: { $0.metres < $1.metres })
            else { return nil }
            return best
        }
        let road = nearest.filter { $0.mark.kind.group == .highway }.min { $0.metres < $1.metres }
        let lines = (nearest.filter { $0.mark.kind.group == .railroad } + [road].compactMap(\.self)).sorted { $0.metres < $1.metres }
        // (side by side, tracks are a few metres apart: each number a little further along its own track)
        let numbers = tracks.keys.sorted { ($0.count, $0) < ($1.count, $1) }
        for (order, number) in numbers.enumerated() {
            let track = tracks[number]!
            let point = flat.point(along: track.line.points, from: track.at, start: track.point, metres: Double(order) * 25)
            found.append(Nearest(mark: Mark(kind: .track, point: point, label: number, route: ""), metres: flat.distance(to: point)))
        }
        found.sort { ($0.metres, $0.mark.label) < ($1.metres, $1.mark.label) }
        let mattering = Set(Group.allCases.filter { away[$0] ?? .infinity <= Self.beside[$0]! })
        return Around(offered: Group.allCases.filter { group in found.contains { $0.mark.kind.group == group } },
                      mattering: mattering, marks: found.map(\.mark), nearest: lines, credits: credits)
    }
}

/// Metres around one place: over a few kilometres the earth is flat enough.
private struct Flat {
    let origin: Point
    let north = 111_320.0
    let east: Double

    init(_ origin: Point) {
        self.origin = origin
        east = 111_320.0 * cos(origin.latitude * .pi / 180)
    }

    func xy(_ point: Point) -> (Double, Double) { ((point.longitude - origin.longitude) * east, (point.latitude - origin.latitude) * north) }

    func place(_ xy: (Double, Double)) -> Point { Point(latitude: origin.latitude + xy.1 / north, longitude: origin.longitude + xy.0 / east) }

    func distance(to point: Point) -> Double { hypot(xy(point).0, xy(point).1) }

    /// The place on the line nearest the origin, and the point it comes after.
    func closest(on line: [Point]) -> (metres: Double, at: Int, point: (Double, Double)) {
        var best = (metres: line.first.map(distance) ?? .infinity, at: 0, point: line.first.map(xy) ?? (0, 0))
        for i in line.indices.dropLast() {
            let (a, b) = (xy(line[i]), xy(line[i + 1]))
            let (dx, dy) = (b.0 - a.0, b.1 - a.1)
            let length = dx * dx + dy * dy
            let t = length > 0 ? max(0, min(1, -(a.0 * dx + a.1 * dy) / length)) : 0
            let point = (a.0 + t * dx, a.1 + t * dy)
            let metres = hypot(point.0, point.1)
            if metres < best.metres { best = (metres, i, point) }
        }
        return best
    }

    /// `metres` further along the line from `start`, or its end.
    func point(along line: [Point], from at: Int, start: (Double, Double), metres: Double) -> Point {
        var (here, left) = (start, metres)
        for next in line.dropFirst(at + 1).map(xy) {
            let step = hypot(next.0 - here.0, next.1 - here.1)
            if step >= left, step > 0 { return place((here.0 + (next.0 - here.0) * left / step, here.1 + (next.1 - here.1) * left / step)) }
            (here, left) = (next, left - step)
        }
        return place(here)
    }
}

/// Little-endian numbers and short texts, in turn.
private struct Bytes {
    let data: Data
    var at = 0

    init(data: Data) { self.data = Data(data) }

    mutating func take(_ count: Int) throws -> Data {
        guard count >= 0, at + count <= data.count else { throw MapLayers.Unreadable() }
        defer { at += count }
        return data.subdata(in: at..<at + count)
    }

    mutating func number<T: FixedWidthInteger>(_: T.Type) throws -> T {
        let size = MemoryLayout<T>.size
        guard at + size <= data.count else { throw MapLayers.Unreadable() }
        defer { at += size }
        return T(littleEndian: data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: T.self) })
    }

    mutating func text() throws -> String { String(decoding: try take(Int(try number(UInt8.self))), as: UTF8.self) }
}
