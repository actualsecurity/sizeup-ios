import Foundation
import Synchronization

/// How long to wait before a screen's read is tried again after the hub was busy or the answer got lost.
///
/// An alert brings every phone at once: those turned away together must not come back together.
public struct Retries: Sendable {
    /// Quick the first time, since someone may be standing in front of the call; never more than this and a second.
    private static let backoff: [TimeInterval] = [0.5, 1, 2, 4]
    /// The most a `Retry-After` is taken for.
    private static let longest: TimeInterval = 10

    private var failures = 0

    public init() {}

    /// Nil: go on in the usual rhythm. `random`: from 0 up to 1.
    public mutating func wait(after failure: HubFailure?, retryAfter: TimeInterval?, random: Double) -> Duration? {
        guard failure == .busy || failure == .unreachable else {
            failures = 0
            return nil
        }
        let own = Self.backoff[min(failures, Self.backoff.count - 1)]
        failures += 1
        return .seconds(max(own, min(retryAfter ?? 0, Self.longest)) + random)
    }
}

/// The hub's `Retry-After`, carried from a request to whoever paces it.
final class RetryNote: Sendable {
    @TaskLocal static var current: RetryNote?
    private let kept = Mutex<TimeInterval?>(nil)
    var seconds: TimeInterval? {
        get { kept.withLock { $0 } }
        set { kept.withLock { $0 = newValue } }
    }
}

/// Reads until cancelled: in the usual rhythm while the hub answers, else as `Retries` has it.
///
/// Whatever a person asks for themselves is read directly, not through here: it never waits.
@MainActor
public func keepReading<C: Clock>(clock: C = ContinuousClock(), random: () -> Double = { .random(in: 0..<1) },
                                  read: () async -> HubFailure?, usually: () async -> Void) async where C.Duration == Duration {
    var retries = Retries()
    while !Task.isCancelled {
        let note = RetryNote()
        let failure = await RetryNote.$current.withValue(note) { await read() }
        if let wait = retries.wait(after: failure, retryAfter: note.seconds, random: random()) {
            // (news from the hub doesn't cut this short: the read after it sees what changed)
            try? await clock.sleep(for: wait)
        } else {
            await usually()
        }
    }
}

/// What an empty list of calls means. Only a read that succeeded says there are none.
public enum EmptyBoard: Equatable, Sendable {
    case noCalls, reading
    case failed(HubFailure)

    public init(asOf: Date?, failure: HubFailure?) {
        self = if let failure { .failed(failure) } else if asOf != nil { .noCalls } else { .reading }
    }
}
