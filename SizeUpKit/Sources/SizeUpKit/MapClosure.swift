import Foundation

/// A street closed to traffic, or partly. The hub doesn't send them yet.
public struct MapClosure: Hashable, Sendable, Identifiable {
    public enum Shape: Hashable, Sendable {
        case line([Point])
        /// A closed stretch of several parts.
        case lines([[Point]])
        /// Areas, each with its rings, the outside first: drawn as their outlines.
        case area([[[Point]]])
        case point(Point)
        /// Only the street's name is known: nothing is drawn.
        case unplaced
    }

    public let id, street: String
    public var words: String
    /// Only this is drawn as closed.
    public let isFull: Bool
    public let shape: Shape

    public init(id: String, street: String, words: String, isFull: Bool, shape: Shape) {
        (self.id, self.street, self.words, self.isFull, self.shape) = (id, street, words, isFull, shape)
    }

    /// What is drawn: its lines, an area's rings closed. Only lines of two points or more.
    public var lines: [[Point]] {
        let lines: [[Point]] = switch shape {
        case .line(let line): [line]
        case .lines(let lines): lines
        case .area(let areas): areas.flatMap(\.self).compactMap { ring in ring.first.map { ring.first == ring.last ? ring : ring + [$0] } }
        case .point, .unplaced: []
        }
        return lines.filter { $0.count > 1 }
    }

    /// Where its sign stands: on its point, on the middle of its longest line, or in the middle of its first area.
    public var signAt: Point? {
        switch shape {
        case .point(let point): return point
        case .unplaced: return nil
        case .area(let areas):
            guard let ring = areas.first?.first, !ring.isEmpty else { return nil }
            return Point(latitude: ring.map(\.latitude).reduce(0, +) / Double(ring.count), longitude: ring.map(\.longitude).reduce(0, +) / Double(ring.count))
        case .line, .lines:
            return lines.max { length($0) < length($1) }.flatMap { Glide.point(on: $0, at: 0.5) }
        }
    }

    private func length(_ line: [Point]) -> Double { zip(line, line.dropFirst()).map { $0.metres(to: $1) }.reduce(0, +) }
}
