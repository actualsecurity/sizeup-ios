import Foundation

/// What a mark is, the most important first: it is drawn over those after it, and they make room for it.
public enum MapRank: Int, CaseIterable, Sendable, Comparable {
    case call, rig, nearestHydrant, closure, sitePoint, hydrant, firehouse, person, layer
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    /// Never left out to make room: a sign, a warning, a person's rig. Points lying on each other are one (`MapStacks`).
    /// Closures' signs, people and the layers' labels give way.
    public var isAlwaysShown: Bool { self != .closure && self != .person && self != .layer }
}

/// What a call's map adds on the ground, from the bottom up: a closed street's wide line never hides the hose.
public enum MapGround: Int, CaseIterable, Sendable {
    case outlines, building, closures, hose
}

/// The call's building. Only the hub's own `outline_ids` say which it is: never a guess from what stands near.
public enum MapOutline {
    /// Each lit building's rings. Empty without the hub's word: then the pin alone, and no sides.
    public static func lit(_ outlines: MapOutlines?) -> [[[Point]]] { outlines?.called.map(\.rings) ?? [] }

    /// A way to the building, ended where it first meets the wall: nothing is drawn over the number on its roof.
    public static func way(_ way: [Point], upTo ring: [Point]) -> [Point] {
        guard ring.count >= 3 else { return way }
        var kept: [Point] = []
        for (from, to) in zip(way, way.dropFirst()) {
            kept.append(from)
            if contains(from, ring) { return kept }
            let meets = zip(ring, ring.dropFirst() + [ring[0]]).compactMap { a, b -> Double? in
                let (dx, dy) = (to.longitude - from.longitude, to.latitude - from.latitude)
                let (ex, ey) = (b.longitude - a.longitude, b.latitude - a.latitude)
                let across = dx * ey - dy * ex
                guard across != 0 else { return nil }
                let part = ((a.longitude - from.longitude) * ey - (a.latitude - from.latitude) * ex) / across
                let side = ((a.longitude - from.longitude) * dy - (a.latitude - from.latitude) * dx) / across
                return (0...1).contains(part) && (0...1).contains(side) ? part : nil
            }
            if let first = meets.min() { return kept + [from.toward(to, by: first)] }
        }
        return way
    }

    static func contains(_ point: Point, _ ring: [Point]) -> Bool {
        var isInside = false
        var last = ring[ring.count - 1]
        for next in ring {
            if (next.latitude > point.latitude) != (last.latitude > point.latitude),
               point.longitude < (last.longitude - next.longitude) * (point.latitude - next.latitude) / (last.latitude - next.latitude) + next.longitude {
                isInside.toggle()
            }
            last = next
        }
        return isInside
    }
}

/// Which mark a tap means. Each takes taps over at least 44 points each way; of those under the finger the most
/// important wins, then the nearest.
public enum MapTap {
    public static let least = 44.0

    /// A mark's box on the screen: its middle and its size, in points.
    public struct Box: Sendable {
        public let id: String
        public let rank: MapRank
        public var x, y: Double
        public let width, height: Double

        public init(id: String, rank: MapRank, x: Double, y: Double, width: Double, height: Double) {
            (self.id, self.rank, self.x, self.y, self.width, self.height) = (id, rank, x, y, width, height)
        }
    }

    public static func hit(_ boxes: [Box], x: Double, y: Double) -> String? { under(boxes, x: x, y: y).first }

    /// All under the finger, the one meant first. Rigs are never moved apart: a tap on several means all of them.
    public static func under(_ boxes: [Box], x: Double, y: Double) -> [String] {
        boxes.filter { abs($0.x - x) <= max($0.width, least) / 2 && abs($0.y - y) <= max($0.height, least) / 2 }
            // (a closure's sign is drawn under every other mark: what is on top gets the tap)
            .sorted { ($0.rank == .closure ? 1 : 0, $0.rank, hypot($0.x - x, $0.y - y), $0.id) < ($1.rank == .closure ? 1 : 0, $1.rank, hypot($1.x - x, $1.y - y), $1.id) }
            .map(\.id)
    }
}

extension Point {
    /// Part of the way to `other`, 0 to 1: a rig's mark on its way to where the rig is now.
    public func toward(_ other: Point, by part: Double) -> Point {
        let part = min(1, max(0, part))
        return Point(latitude: latitude + (other.latitude - latitude) * part, longitude: longitude + (other.longitude - longitude) * part)
    }
}

/// A mark's way to its next place: along the street that was ahead of it where the new place lies on that street, so
/// that it goes round a bend and not through the houses. Straight there otherwise.
public enum Glide {
    /// A place this far off the street ahead was not reached along it. In metres.
    private static let offStreet = 25.0

    public static func way(from: Point, to: Point, along ahead: [Point]) -> [Point] {
        var best: (off: Double, leg: Int)?
        for leg in ahead.indices.dropLast() {
            let a = ahead[leg], b = ahead[leg + 1]
            let narrow = cos(a.latitude * .pi / 180)
            let (x, y) = ((b.longitude - a.longitude) * narrow, b.latitude - a.latitude)
            let (u, v) = ((to.longitude - a.longitude) * narrow, to.latitude - a.latitude)
            let length = x * x + y * y
            let off = a.toward(b, by: length > 0 ? (u * x + v * y) / length : 0).metres(to: to)
            if off < (best?.off ?? offStreet) { best = (off, leg) }
        }
        guard let best else { return [from, to] }
        return [from] + ahead.prefix(best.leg + 1).dropFirst() + [to]
    }

    /// Whether a mark is seen to go from one place to the next. Not into a guess, not over a silence of more than a
    /// minute and not over more than 500 m: then it just appears there.
    public static func isShown(from: Point, to: Point, after seconds: Double, isEstimate: Bool) -> Bool {
        !isEstimate && seconds <= 60 && from.metres(to: to) <= 500
    }

    /// The point part of the way, 0 to 1, by length.
    public static func point(on way: [Point], at part: Double) -> Point? {
        let legs = zip(way, way.dropFirst()).map { $0.metres(to: $1) }
        let part = max(0, min(1, part))
        var left = part * legs.reduce(0, +)
        if part == 1 { return way.last }
        for (leg, length) in legs.enumerated() {
            if left <= length, length > 0 { return way[leg].toward(way[leg + 1], by: left / length) }
            left -= length
        }
        return way.last
    }
}

/// Where a label goes. Only labels choose a side: what they name stays where it is, whatever it lies on.
/// The map's layers each draw one piece of the zooms.
public enum MapBands {
    /// Ranks whose pieces follow one another: a mark is drawn by each piece it shows in, not by one alone.
    public static func areCut(_ rank: MapRank) -> Bool {
        switch rank {
        case .hydrant, .nearestHydrant, .firehouse, .rig: true
        default: false
        }
    }

    /// Two pieces, one up to this zoom and one from it: of rigs and firehouses.
    public static func pieces(cutAt zoom: Double) -> [(Double, Double)] { [(0, zoom), (zoom, 24)] }

    /// Whether the piece that starts at this zoom draws a mark shown from `from` up to `upTo`.
    public static func holds(_ piece: Double, from: Double, upTo: Double) -> Bool { from <= piece && piece < upTo }
}

/// Where a firehouse's name may stand. The codes of rigs sent and not yet gone are written left of its sign, and
/// stay there to be read.
public enum FirehouseName {
    public enum Side: CaseIterable, Sendable { case right, left, below, above }

    public static func sides(isSending: Bool) -> [Side] { Side.allCases.filter { !isSending || $0 != .left } }
}

public enum MapLabel {
    /// On the screen, in points, from the middle of what is named.
    public struct Move: Hashable, Sendable {
        public var x, y: Double
        public init(x: Double = 0, y: Double = 0) { (self.x, self.y) = (x, y) }
    }

    /// Beside its box: the first side that is free, right, left, below, above. With none free it goes below, under
    /// whatever is there, so that no label ever lies on another, on a rig or on the pin.
    public static func beside(_ box: MapTap.Box, width: Double, height: Double, clearOf taken: [MapTap.Box]) -> Move {
        let (across, down) = ((box.width + width) / 2, (box.height + height) / 2)
        let sides = [Move(x: across), Move(x: -across), Move(y: down), Move(y: -down)]
        func touched(_ move: Move) -> MapTap.Box? {
            taken.first { other in
                let apart = apart(from: other)
                // (touching is free: the label stands edge to edge with its own box, which a sum of fractions may miss by a hair)
                return abs(box.x + move.x - other.x) < (width + other.width) / 2 + apart - 0.01
                    && abs(box.y + move.y - other.y) < (height + other.height) / 2 + apart - 0.01
            }
        }
        if let free = sides.first(where: { touched($0) == nil }) { return free }
        var move = Move(y: down)
        // (each step ends lower than the last, past one more box)
        while let other = touched(move) { move.y = other.y - box.y + (other.height + height) / 2 + max(4, apart(from: other)) }
        return move
    }

    /// An old rig with its code on the roof is written with its age alone only where that reads as its own: right
    /// beside it, and beside no other of `rigs`. Anywhere else the words name it ("E61 · 12 min"), placed as the wider
    /// words they are.
    public static func aged(_ box: MapTap.Box, bare: (width: Double, height: Double), named: (width: Double, height: Double),
                            clearOf taken: [MapTap.Box], rigs: [MapTap.Box]) -> (move: Move, isNamed: Bool) {
        let move = beside(box, width: bare.width, height: bare.height, clearOf: taken)
        let (across, down) = ((box.width + bare.width) / 2, (box.height + bare.height) / 2)
        let isItsSide = [Move(x: across), Move(x: -across), Move(y: down), Move(y: -down)].contains(move)
        let isByAnother = rigs.contains { other in
            other.id != box.id && abs(box.x + move.x - other.x) < (bare.width + other.width) / 2 + 4
                && abs(box.y + move.y - other.y) < (bare.height + other.height) / 2 + 4
        }
        if isItsSide, !isByAnother { return (move, false) }
        return (beside(box, width: named.width, height: named.height, clearOf: taken), true)
    }

    /// The room a label leaves: 6 points to the call's pin, 4 to another label.
    private static func apart(from other: MapTap.Box) -> Double { other.rank == .call ? 6 : other.id.hasPrefix("tag:") ? 4 : 0 }
}
