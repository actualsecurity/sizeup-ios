import Foundation

/// A street closed to traffic, or partly. The hub doesn't send them yet.
public struct MapClosure: Hashable, Sendable, Identifiable {
    public enum Shape: Hashable, Sendable {
        case line([Point])
        case point(Point)
        /// Only the street's name is known: nothing is drawn.
        case unplaced
    }

    public let id, street, words: String
    /// Only this is drawn as closed.
    public let isFull: Bool
    public let shape: Shape

    public init(id: String, street: String, words: String, isFull: Bool, shape: Shape) {
        (self.id, self.street, self.words, self.isFull, self.shape) = (id, street, words, isFull, shape)
    }
}
