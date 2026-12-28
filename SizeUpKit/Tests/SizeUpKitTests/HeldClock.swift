import Synchronization

/// Shut until it is opened: whoever comes before that waits, cancelled or not.
final class Gate: Sendable {
    private struct State { var isOpen = false; var waiting: [CheckedContinuation<Void, Never>] = [] }
    private let state = Mutex(State())
    /// How many stand before it.
    var waiting: Int { state.withLock { $0.waiting.count } }

    func pass() async {
        await withCheckedContinuation { one in
            let isOpen = state.withLock { state in
                if !state.isOpen { state.waiting.append(one) }
                return state.isOpen
            }
            if isOpen { one.resume() }
        }
    }

    func open() {
        let waiting = state.withLock { state in
            defer { (state.isOpen, state.waiting) = (true, []) }
            return state.waiting
        }
        waiting.forEach { $0.resume() }
    }
}

/// Stands still until a test lets it go, and then every wait on it is over at once: how busy the machine is changes nothing.
struct HeldClock: Clock {
    struct Instant: InstantProtocol {
        var offset = Duration.zero
        func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
        func duration(to other: Instant) -> Duration { other.offset - offset }
        static func < (a: Instant, b: Instant) -> Bool { a.offset < b.offset }
    }
    private let gate = Gate()
    var now: Instant { Instant() }
    var minimumResolution: Duration { .zero }
    func sleep(until _: Instant, tolerance _: Duration?) async throws {
        await gate.pass()
        try Task.checkCancellation()
    }
    func letGo() { gate.open() }
}
