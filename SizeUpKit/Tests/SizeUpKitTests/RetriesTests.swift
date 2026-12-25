import Foundation
import SizeUpAPI
import Synchronization
import Testing
@testable import SizeUpKit

/// A clock that only notes how long it was asked to sleep, and moves there at once.
private final class InventedClock: Clock {
    /// Sleeps this long or longer don't end by themselves: only by being cancelled.
    let stallsFrom: Duration?
    init(stallsFrom: Duration? = nil) { self.stallsFrom = stallsFrom }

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
        let long = state.withLock {
            let long = $0.now.duration(to: deadline)
            $0.slept.append(long)
            $0.now = deadline
            return long
        }
        if let stallsFrom, long >= stallsFrom { try await Task.sleep(for: .seconds(60)) }
    }
}

/// Runs the loop over these answers, one read each; "usual" where it went on as always.
@MainActor private func waits(_ answers: [(HubFailure?, retryAfter: TimeInterval?)], random: Double = 0,
                              ringingAt: Set<Int> = [], isUnderAlarm: Bool = false) async -> [String] {
    let bell = Bell()
    let clock = InventedClock()
    var said: [String] = [], next = 0, seen = 0
    func note() {
        for wait in clock.slept.dropFirst(seen) { said.append("\(Double(wait.components.seconds) + Double(wait.components.attoseconds) / 1e18)") }
        seen = clock.slept.count
    }
    let loop = Task {
        await keepReading(pressing: bell, isUnderAlarm: { isUnderAlarm }, clock: clock, random: { random }) {
            note()
            guard next < answers.count else {
                withUnsafeCurrentTask { $0?.cancel() }
                return nil
            }
            // (news while this read is out)
            if ringingAt.contains(next) { bell.ring() }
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

    @Test func pressingNewsEndsTheWaitOnceAndTheBackOffStartsOver() async {
        let busy = (HubFailure?.some(.busy), retryAfter: TimeInterval?.none)
        // News while the fourth read is out: instead of 4 s, the chance's own quarter second. Turned away again: from 0.5.
        #expect(await waits(Array(repeating: busy, count: 6), random: 0.25, ringingAt: [3]) == ["0.75", "1.25", "2.25", "0.25", "0.75", "1.25"])
    }

    @Test func newsDuringAWaitEndsItWithinASecond() async {
        let clock = InventedClock(stallsFrom: .seconds(5)), bell = Bell()
        var reads = 0
        let loop = Task {
            await keepReading(pressing: bell, clock: clock, random: { 0.5 }) {
                reads += 1
                if reads == 1 { RetryNote.current?.seconds = 10 }
                if reads == 2 { withUnsafeCurrentTask { $0?.cancel() } }
                return .busy
            } usually: {}
        }
        for _ in 0..<300 where clock.slept.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(reads == 1 && clock.slept == [.seconds(10.5)])
        bell.ring()
        for _ in 0..<300 where reads < 2 { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(reads == 2 && clock.slept.dropFirst().first == .seconds(0.5))
        loop.cancel()
    }

    @Test func alarmsAndNewCallsArePressingAndNothingElse() {
        var news = PressingNews()
        // An alarm every time; a new call once, however often it changes before it is read; not one the phone has.
        let said = [News.changed(kind: "alarm", id: "a1"), .changed(kind: "alarm", id: "a1"), .changed(kind: "incident", id: "2"),
                    .changed(kind: "incident", id: "2"), .changed(kind: "incident", id: "1"), .changed(kind: "responders", id: "1"),
                    .changed(kind: "duty", id: "1"), .changed(kind: "incoming_page", id: "current"), .listening, .quiet, .closing(reason: "")]
        let pressing = said.map { news.isPressing($0, listed: ["1"]) }
        #expect(pressing == [true, true, true] + Array(repeating: false, count: 8))
    }

    @Test func underAnOpenAlarmNoWaitIsOverThreeSeconds() async {
        #expect(await waits([(.busy, 10), (.busy, 120)], isUnderAlarm: true) == ["2.0", "2.0"])
        #expect(await waits([(.busy, 10)], random: 0.999, isUnderAlarm: true).compactMap(Double.init).max()! < 3)
        // The quick first retry stays as it was.
        #expect(await waits([(.busy, nil)], random: 0.25, isUnderAlarm: true) == ["0.75"])
    }

    @Test func anAlarmCountsOnItsOwnCallUntilItIsOver() throws {
        func alarm(_ changes: [String: Any]) throws -> Alarm {
            let json = try fixture("Alarm").merging(["incident_id": "1042", "clear_at": NSNull(), "ack_at": NSNull()]) { $1 }.merging(changes) { $1 }
            return Alarm(try JSONDecoder().decode(Components.Schemas.Alarm.self, from: JSONSerialization.data(withJSONObject: json)))
        }
        let raised = try alarm([:]), seen = try alarm(["ack_at": 900, "ack_by": "x"]), over = try alarm(["clear_at": 900, "clear_by": "x"])
        #expect(Alarm.isOpen([raised], on: ["1042"]) && Alarm.isOpen([over, seen], on: ["1042"]))
        #expect(!Alarm.isOpen([raised], on: ["1041"]) && !Alarm.isOpen([over], on: ["1042"]) && !Alarm.isOpen([raised], on: []))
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
