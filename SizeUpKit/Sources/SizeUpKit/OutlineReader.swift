import Foundation

/// One thing that stands on the ground: a building, driveway, parking lot or wall.
public struct OutlineShape: Hashable, Sendable, Identifiable {
    public enum Kind: Hashable, Sendable { case building, driveway, parking, wall }

    public struct Number: Hashable, Sendable {
        public let label: String
        /// Where it goes, when the hub says; else the map places it inside the outline.
        public let at: Point?
        public init(label: String, at: Point?) { (self.label, self.at) = (label, at) }
    }

    /// A building's is the one a call's size-up names. A shape of several parts is several of these under one id.
    public let id: String
    public let kind: Kind
    /// The outside first, any others are holes; closed by whoever draws it. A wall is one open line.
    public let rings: [[Point]]
    public let numbers: [Number]

    public var number: String { numbers.first?.label ?? "" }
    public var numberAt: Point? { numbers.first?.at }

    public init(id: String, kind: Kind, rings: [[Point]], numbers: [Number]) {
        (self.id, self.kind, self.rings, self.numbers) = (id, kind, rings, numbers)
    }

    public init(id: String, kind: Kind, rings: [[Point]], number: String = "", numberAt: Point? = nil) {
        self.init(id: id, kind: kind, rings: rings, numbers: number.isEmpty ? [] : [Number(label: number, at: numberAt)])
    }
}

/// Reads a tile in the hub's `delta-1`. Everything is bounded: a damaged file gives less, or nothing, never a crash.
enum OutlineReader {
    static let format = "delta-1"
    private static let partsMax = 64, ringsMax = 64, numbersMax = 24, valuesMax = 20_000, pointsMax = 200_000, stepMax = 100_000_000

    /// Nil: not a tile this version can read.
    static func shapes(_ tile: Data) -> [OutlineShape]? {
        (try? JSONSerialization.jsonObject(with: tile)).flatMap { shapes(object: $0) }
    }

    static func shapes(object: Any) -> [OutlineShape]? {
        guard let tile = object as? [String: Any], tile["format"] as? String == format,
              let origin = tile["origin"] as? [Double], origin.count == 2, abs(origin[0]) <= 180, abs(origin[1]) <= 90,
              let scale = tile["scale"] as? Int, scale > 0, scale <= 1_000_000_000 else { return nil }
        var budget = pointsMax
        func point(_ x: Int, _ y: Int) -> Point? {
            let longitude = origin[0] + Double(x) / Double(scale), latitude = origin[1] + Double(y) / Double(scale)
            guard abs(longitude) <= 180, abs(latitude) <= 90 else { return nil }
            return Point(latitude: latitude, longitude: longitude)
        }
        // [x0, y0, dx1, dy1, ...]: the first point, then steps.
        func line(_ value: Any, atLeast: Int) -> [Point]? {
            guard let flat = value as? [Int], flat.count >= atLeast * 2, flat.count <= valuesMax, flat.count.isMultiple(of: 2),
                  flat.count / 2 <= budget else { return nil }
            var x = 0, y = 0, points: [Point] = []
            points.reserveCapacity(flat.count / 2)
            for index in stride(from: 0, to: flat.count, by: 2) {
                guard flat[index].magnitude <= stepMax, flat[index + 1].magnitude <= stepMax else { return nil }
                (x, y) = (x + flat[index], y + flat[index + 1])
                guard let next = point(x, y) else { return nil }
                points.append(next)
            }
            budget -= points.count
            return points
        }
        func numbers(_ value: Any?) -> [OutlineShape.Number] {
            (value as? [[Any]] ?? []).prefix(numbersMax).compactMap { entry in
                guard let label = entry.first as? String, !label.isEmpty, label.count <= 16 else { return nil }
                var at: Point?
                if entry.count == 3, let x = entry[1] as? Int, let y = entry[2] as? Int, x.magnitude <= stepMax, y.magnitude <= stepMax {
                    at = point(x, y)
                }
                return OutlineShape.Number(label: label, at: at)
            }
        }

        var shapes: [OutlineShape] = []
        let kinds: [(String, OutlineShape.Kind)] = [("buildings", .building), ("driveways", .driveway), ("parking", .parking), ("walls", .wall)]
        for (name, kind) in kinds {
            for case let entry as [String: Any] in tile[name] as? [Any] ?? [] {
                guard let id = entry["id"] as? String, !id.isEmpty, id.count <= 200, let first = entry["p"] else { continue }
                var said = numbers(entry["n"])
                for part in ([first] + (entry["more"] as? [Any] ?? [])).prefix(partsMax) {
                    let rings: [[Point]]
                    if kind == .wall {
                        guard let one = line(part, atLeast: 2) else { continue }
                        rings = [one]
                    } else {
                        guard let list = part as? [Any], let outside = list.first.flatMap({ line($0, atLeast: 3) }) else { continue }
                        rings = [outside] + list.dropFirst().prefix(ringsMax - 1).compactMap { line($0, atLeast: 3) }
                    }
                    shapes.append(OutlineShape(id: id, kind: kind, rings: rings, numbers: said))
                    said = []                                  // (said once, on the first part)
                }
            }
        }
        return shapes
    }
}
