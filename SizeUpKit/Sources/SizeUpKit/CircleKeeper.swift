import Foundation

/// What iOS says of one circle: in it, out of it, or that it can't say.
struct CircleWord: Sendable {
    let key: String
    let inside: Bool?
    let date: Date
}

/// The circles iOS holds for the app (`CLMonitor`).
@MainActor protocol Circles: Sendable {
    /// Nil: no answer, which is not "none".
    func keys() async -> [String]?
    /// Whether the one of this name is that circle.
    func holds(_ region: Presence.Region) async -> Bool
    /// In place of any of this name. `inside`: iOS starts from the phone being in it, and says so once it finds it is
    /// not; else it starts from knowing nothing.
    func add(_ region: Presence.Region, inside: Bool) async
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

    /// Whether some of what was to be taken off may still be there.
    var isOwed: Bool { clears != cleared }

    /// One thing at a time.
    private func next(_ work: @escaping @MainActor () async -> Void) async {
        let before = last
        let mine = Task {
            await before?.value
            await work()
        }
        last = mine
        await mine.value
    }

    func match() async { await next { await self.pass() } }

    /// Tells iOS the phone is in this one, if it is still wanted by then. A later pass leaves it: it is as wanted.
    func assume(_ region: Presence.Region) async {
        await next {
            guard self.wanted().contains(region), !self.isOwed else { return }
            await self.open().add(region, inside: true)
        }
    }

    /// Lets go of the monitor, between passes: the next one opens another.
    func reopen(_ close: @escaping @MainActor () -> Void) async { await next { close() } }

    private func pass() async {
        let circles = await open()
        let asked = clears
        let isCleared = cleared != asked
        for key in await circles.keys() ?? [] {
            // (gone from the list, or moved: iOS starts over on it)
            if !isCleared, let region = wanted().first(where: { $0.key == key }), await circles.holds(region) { continue }
            await circles.remove(key)
        }
        let left = await circles.keys()
        // (done only when iOS says that nothing unwanted is left; else it is tried again at the next pass)
        if let left, left.allSatisfy({ key in wanted().contains { $0.key == key } }) { cleared = asked }
        let watched = Set(left ?? [])
        // (iOS watches at most 20 for one app. With no answer all are added: each takes the place of the old one.)
        for region in wanted().prefix(20) where !watched.contains(region.key) { await circles.add(region, inside: false) }
    }
}
