import Foundation

/// What iOS says of one circle: in it, out of it, or that it can't say.
struct CircleWord: Sendable {
    let key: String
    let inside: Bool?
    let date: Date
}

/// The circles iOS holds for the app (`CLMonitor`).
@MainActor protocol Circles: Sendable {
    func keys() async -> [String]
    /// Whether the one of this name is that circle.
    func holds(_ region: Presence.Region) async -> Bool
    func add(_ region: Presence.Region) async
    func remove(_ key: String) async
    /// What iOS has on record of this one.
    func said(_ key: String) async -> CircleWord?
    /// What it says from now on. Asked for once.
    func words() async -> AsyncStream<CircleWord>
}

/// Makes iOS's circles those that are wanted. One pass at a time, each by what is wanted then: one asked for while
/// another is adding takes off what that one adds, so nothing stays watched after "off".
@MainActor final class CircleKeeper {
    private let open: () async -> any Circles
    private let wanted: () -> [Presence.Region]

    init(open: @escaping () async -> any Circles, wanted: @escaping () -> [Presence.Region]) {
        (self.open, self.wanted) = (open, wanted)
    }

    /// Everything iOS holds is to go: what is wanted after this is watched from the start.
    func clear() { clears += 1 }

    private var clears = 0, cleared = 0
    private var last: Task<Void, Never>?

    func match() async {
        let before = last
        let mine = Task {
            await before?.value
            await pass()
        }
        last = mine
        await mine.value
    }

    private func pass() async {
        let circles = await open()
        let isCleared = cleared != clears
        cleared = clears
        for key in await circles.keys() {
            // (gone from the list, or moved: iOS starts over on it)
            if !isCleared, let region = wanted().first(where: { $0.key == key }), await circles.holds(region) { continue }
            await circles.remove(key)
        }
        let watched = Set(await circles.keys())
        // (iOS watches at most 20 for one app)
        for region in wanted().prefix(20) where !watched.contains(region.key) { await circles.add(region) }
    }
}
