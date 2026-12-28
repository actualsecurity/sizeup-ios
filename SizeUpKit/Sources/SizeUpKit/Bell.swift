import Foundation

/// Wakes whoever waits for news.
@MainActor
public final class Bell {
    /// How often it has rung, in all and for what can't wait.
    public struct Rings: Equatable, Sendable { var all = 0, urgent = 0 }
    public enum Answer: Sendable { case nothing, news, urgent }

    public private(set) var rings = Rings()
    private var waiting: [UUID: CheckedContinuation<Void, Never>] = [:]

    public init() {}

    public func ring(isUrgent: Bool = false) {
        rings.all += 1
        if isUrgent { rings.urgent += 1 }
        for id in waiting.keys { wake(id) }
    }

    /// `heard`: the rings already answered to. One since then is answered at once.
    public func wait(since heard: Rings, upTo limit: Duration, clock: any Clock<Duration> = ContinuousClock()) async -> Answer {
        if rings == heard { await sleep(limit, clock) }
        return rings.urgent != heard.urgent ? .urgent : rings != heard ? .news : .nothing
    }

    private func sleep(_ limit: Duration, _ clock: any Clock<Duration>) async {
        let id = UUID()
        let timer = Task {
            try? await clock.sleep(for: limit)
            wake(id)
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation {
                waiting[id] = $0
                if Task.isCancelled { wake(id) }
            }
        } onCancel: { Task { @MainActor in wake(id) } }
        timer.cancel()
    }

    private func wake(_ id: UUID) { waiting.removeValue(forKey: id)?.resume() }
}
