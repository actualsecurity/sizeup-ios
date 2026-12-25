import Foundation
import Synchronization
import Testing
@testable import SizeUpKit

/// A clock that only notes how long it was asked to sleep, and moves there at once.
private final class InventedClock: Clock {
    struct Instant: InstantProtocol {
        var at: Duration = .zero
        func advanced(by duration: Duration) -> Instant { Instant(at: at + duration) }
        func duration(to other: Instant) -> Duration { other.at - at }
        static func < (a: Instant, b: Instant) -> Bool { a.at < b.at }
    }
    private let state = Mutex((now: Instant(), slept: [Duration]()))
    var now: Instant { state.withLock { $0.now } }
    var minimumResolution: Duration { .zero }
    var slept: [Duration] { state.withLock { $0.slept } }
    func sleep(until deadline: Instant, tolerance _: Duration?) async throws {
        state.withLock {
            $0.slept.append($0.now.duration(to: deadline))
            $0.now = deadline
        }
    }
}

/// Runs the loop over these answers, one read each; "usual" where it went on as always.
@MainActor private func waits(_ answers: [(HubFailure?, retryAfter: TimeInterval?)], random: Double = 0) async -> [String] {
    let clock = InventedClock()
    var said: [String] = [], next = 0, seen = 0
    func note() {
        for wait in clock.slept.dropFirst(seen) { said.append("\(Double(wait.components.seconds) + Double(wait.components.attoseconds) / 1e18)") }
        seen = clock.slept.count
    }
    let loop = Task {
        await keepReading(clock: clock, random: { random }) {
            note()
            guard next < answers.count else {
                withUnsafeCurrentTask { $0?.cancel() }
                return nil
            }
            defer { next += 1 }
            RetryNote.current?.seconds = answers[next].retryAfter
            return answers[next].0
        } usually: {
            if !Task.isCancelled { said.append("usual") }
        }
    }
    await loop.value
    return said
}

@MainActor struct RetriesTests {
    @Test func theFirstRetryIsQuickAndItBacksOffToFiveSecondsAtMost() async {
        let dropped = (HubFailure?.some(.unreachable), retryAfter: TimeInterval?.none)
        #expect(await waits(Array(repeating: dropped, count: 6)) == ["0.5", "1.0", "2.0", "4.0", "4.0", "4.0"])
        #expect(await waits(Array(repeating: dropped, count: 6), random: 0.999).compactMap(Double.init).max()! < 5)
    }

    @Test func theHubsRetryAfterIsKeptToWithinReasonAndSpread() async {
        #expect(await waits([(.busy, 3)], random: 0.25) == ["3.25"])
        #expect(await waits([(.busy, 3)], random: 0.75) == ["3.75"])
        #expect(await waits([(.busy, 120)], random: 0.5) == ["10.5"])
        // Going on, the wait grows past a short one.
        #expect(await waits([(.busy, 1), (.busy, 1), (.busy, 1), (.busy, 1)]) == ["1.0", "1.0", "2.0", "4.0"])
    }

    @Test func aNormalAnswerBringsTheUsualRhythmBackAtOnce() async {
        #expect(await waits([(.busy, nil), (.busy, nil), (nil, nil), (.unreachable, nil)]) == ["0.5", "1.0", "usual", "0.5"])
    }

    @Test(arguments: [HubFailure.signInNeeded, .notServed, .unexpected, .noSuchCall])
    func whatWaitingWontHelpGoesOnAsAlways(failure: HubFailure) async {
        #expect(await waits([(failure, nil), (failure, nil)]) == ["usual", "usual"])
    }

    @Test(arguments: [429, 503]) func theRetryAfterOfABusyAnswerIsRead(status: Int) async {
        let note = RetryNote()
        let fake = FakeHub(status, Data(#"{"error":{"code":"x","message":"y"}}"#.utf8), retryAfter: "7")
        await RetryNote.$current.withValue(note) {
            await #expect(throws: HubFailure.busy) { try await fake.client().board() }
        }
        #expect(note.seconds == 7)
    }

    @Test func onlyAReadThatSucceededSaysThereAreNoCalls() {
        let read = Date(timeIntervalSince1970: 1000)
        #expect(EmptyBoard(asOf: read, failure: nil) == .noCalls)
        #expect(EmptyBoard(asOf: nil, failure: nil) == .reading)
        for failure in [HubFailure.busy, .unreachable, .unexpected] {
            #expect(EmptyBoard(asOf: nil, failure: failure) == .failed(failure))
            #expect(EmptyBoard(asOf: read, failure: failure) == .failed(failure))
        }
    }
}
