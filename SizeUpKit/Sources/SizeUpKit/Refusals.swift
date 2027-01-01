/// Which button has to say that a tap on it did nothing (#129). A button that has just moved takes none; whoever pressed
/// it is told, also when the finger was already on it as it moved away and is lifted beside it.
public struct Refusals: Equatable, Sendable {
    /// The button saying so now.
    public private(set) var key: String?
    /// Goes up every time it is said: said again, it is felt and read out again.
    public private(set) var count = 0
    private var held: String?
    /// Moved while a finger was on it.
    private var moved: String?

    public init() {}

    public mutating func say(_ key: String) {
        self.key = key
        count += 1
    }

    /// A button's action: whether it may do what it says. `isSettling`: the buttons have just moved.
    public mutating func takes(_ key: String, isSettling: Bool) -> Bool {
        (held, moved) = (nil, nil)
        if isSettling { say(key) } else { self.key = nil }
        return !isSettling
    }

    /// A finger comes to a button or leaves it, on it or beside it.
    public mutating func press(_ key: String, isDown: Bool) {
        if isDown {
            (held, moved) = (key, nil)
        } else if held == key {
            held = nil
            if moved == key { say(key) }
            moved = nil
        }
    }

    /// The buttons have just moved: one under a finger says so at once, and again when the finger is lifted.
    public mutating func buttonsMoved() {
        guard let held else { return }
        moved = held
        say(held)
    }

    /// Said for long enough.
    public mutating func quiet() { key = nil }
}
