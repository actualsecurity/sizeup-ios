import Foundation

/// Sides A to D of the call's building: A faces the street of the address, then B, C and D clockwise. Only when that
/// street is known for sure (the address's own, not just the nearest one); else no letters.
public enum MapSides {
    public struct Street: Sendable {
        public let name: String
        public let line: [Point]
        public init(name: String, line: [Point]) { (self.name, self.line) = (name, line) }
    }

    public struct Letter: Hashable, Sendable {
        public let letter: String
        public let point: Point
    }

    /// The building's own street is at most this far from its middle. In metres.
    private static let near = 80.0

    public static func letters(around ring: [Point], address: String, streets: [Street]) -> [Letter] {
        guard ring.count >= 3, let wanted = street(of: address) else { return [] }
        let count = Double(ring.count)
        let middle = Point(latitude: ring.map(\.latitude).reduce(0, +) / count, longitude: ring.map(\.longitude).reduce(0, +) / count)
        let flat = Flat(middle)
        let closest = streets.filter { plain($0.name) == wanted }.map { flat.closest(on: $0.line) }.min { $0.metres < $1.metres }
        guard let closest, closest.metres <= near, closest.metres > 0 else { return [] }
        let toStreet = atan2(closest.point.0, closest.point.1)          // (from north, clockwise)
        let out = (ring.map { flat.distance(to: $0) }.max() ?? 0) + 6
        return ["A", "B", "C", "D"].enumerated().map { side, letter in
            let angle = toStreet + Double(side) * .pi / 2
            return Letter(letter: letter, point: flat.place((out * sin(angle), out * cos(angle))))
        }
    }

    /// The street of an address that starts with a house number.
    static func street(of address: String) -> String? {
        let first = address.split(separator: ",").first.map(String.init) ?? address
        guard let number = first.prefixMatch(of: /\s*\d+[A-Za-z]?(-\d+[A-Za-z]?)?\s+/) else { return nil }
        let name = plain(String(first[number.range.upperBound...]))
        return name.isEmpty ? nil : name
    }

    /// One spelling for "Example Ave." and "Example Avenue".
    static func plain(_ name: String) -> String {
        let long = ["st": "street", "ave": "avenue", "av": "avenue", "rd": "road", "dr": "drive", "pl": "place", "ct": "court", "ln": "lane",
                    "blvd": "boulevard", "ter": "terrace", "pkwy": "parkway", "cir": "circle", "hwy": "highway", "n": "north", "s": "south",
                    "e": "east", "w": "west"]
        return name.lowercased().split { !$0.isLetter && !$0.isNumber }.map { long[String($0)] ?? String($0) }.joined(separator: " ")
    }
}
