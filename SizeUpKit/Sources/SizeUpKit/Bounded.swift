/// `work`'s answer, or nil when it hasn't come within `limit`: a call into iOS that never comes back holds nothing up.
/// `late` runs if it comes back after all.
@MainActor func within<T: Sendable>(_ limit: Duration, late: @escaping @MainActor () -> Void = {},
                                    _ work: @escaping @MainActor () async -> T) async -> T? {
    let (answers, out) = AsyncStream<T>.makeStream()
    var isGivenUp = false
    Task {
        let answer = await work()
        if isGivenUp { return late() }
        out.yield(answer)
        out.finish()
    }
    let timer = Task {
        try? await Task.sleep(for: limit)
        out.finish()
    }
    defer { timer.cancel() }
    var iterator = answers.makeAsyncIterator()
    let answer = await iterator.next()
    isGivenUp = answer == nil
    return answer
}

/// iOS's circles with a limit on every call, the opening too: the passes of `CircleKeeper` wait for one another, so
/// one call that never came back would stop all that follow. `late`: a change that was given up on was made after all.
@MainActor final class BoundedCircles: Circles {
    private let limit: Duration
    private let open: () async -> any Circles
    private var opening: Task<any Circles, Never>?
    var late: @MainActor () -> Void = {}

    init(limit: Duration, open: @escaping () async -> any Circles) {
        (self.limit, self.open) = (limit, open)
    }

    /// The next call opens a new monitor. Only one of a name may be open: the old one is let go of first.
    func close() { opening = nil }

    /// Whether it was ever asked for.
    var isOpened: Bool { opening != nil }

    /// Only one monitor of a name may be open.
    private func opened() async -> any Circles {
        if opening == nil {
            let open = open
            opening = Task { await open() }
        }
        return await opening!.value
    }

    func keys() async -> [String]? { await within(limit, late: late) { await self.opened().keys() } ?? nil }

    func holds(_ region: Presence.Region) async -> Bool { await within(limit) { await self.opened().holds(region) } ?? false }

    func add(_ region: Presence.Region, inside: Bool) async { await within(limit, late: late) { await self.opened().add(region, inside: inside) } }

    func remove(_ key: String) async { await within(limit, late: late) { await self.opened().remove(key) } }

    func said(_ key: String) async -> CircleWord? { await within(limit) { await self.opened().said(key) } ?? nil }

    /// With no limit: only the reader waits for it. Given up on and dropped, iOS's events would end for good.
    func words() async -> AsyncStream<CircleWord> { await opened().words() }
}
