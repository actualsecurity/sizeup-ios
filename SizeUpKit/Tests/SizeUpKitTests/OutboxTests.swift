import Foundation
import Testing
@testable import SizeUpKit

private func tap(_ clock: TimeInterval, boot: String = "a") -> Tap { Tap(boot: boot, clock: clock, wall: Date(timeIntervalSince1970: 1_000_000 + clock)) }
private func hubTime(_ clock: TimeInterval) -> Date { Date(timeIntervalSince1970: 5_000_000 + clock) }
private let coming = Statement.answer(.toStation, call: "1"), standDown = Statement.answer(.notComing, call: "1")

@Test func itWaitsUntilTheHubHasIt() throws {
    var box = Outbox()
    box.say(coming, at: tap(0))
    let change = try #require(box.next)
    #expect(box.unsent(.call("1")) == coming && change.count == 1)
    box.heard(.taken(at: hubTime(0)), of: change, last: 1, at: tap(1))
    #expect(box.next == nil && box.unsent(.call("1")) == nil)
}

@Test func onlyTheNewestOnEachCallIsSent() throws {
    var box = Outbox()
    box.say(coming, at: tap(0))
    box.say(.answer(.toScene, call: "2"), at: tap(1))
    let first = try #require(box.next)
    box.say(standDown, at: tap(2))
    #expect(box.unsent(.call("1")) == standDown && box.unsent(.call("2")) == .answer(.toScene, call: "2"))
    // The answer to the first comes after the second tap: the second still has to go.
    box.heard(.taken(at: hubTime(0)), of: first, last: 1, at: tap(3))
    #expect(box.unsent(.call("1")) == standDown)
}

@Test func whatWasSaidOnAnotherPhoneSinceStands() throws {
    var box = Outbox()
    box.say(coming, at: tap(0))
    let change = try #require(box.next)
    let isDone = box.heard(.other(at: hubTime(50), now: hubTime(60)), of: change, last: 1, at: tap(60))
    #expect(isDone == .settled)
    #expect(box.next == nil)
}

@Test(arguments: [Outbox.Outcome.other(at: hubTime(-100), now: hubTime(1)), .other(at: nil, now: hubTime(1)), .countUsed])
func aCountThatStartedOverGoesOnFromTheHubs(outcome: Outbox.Outcome) throws {
    var box = Outbox()
    box.say(coming, at: tap(0))
    let first = try #require(box.next)
    let isDone = box.heard(outcome, of: first, last: 58, at: tap(1))
    #expect(isDone == .again)
    let again = try #require(box.next)
    #expect(again.count == 59 && again.statement == coming && again.tap == tap(0))
    // Never for ever.
    let isDoneNow = box.heard(outcome, of: again, last: 58, at: tap(2))
    #expect(isDoneNow == .lost)
    #expect(box.next == nil)
}

@Test func whatTheHubLostIsSentOnceMore() throws {
    var box = Outbox()
    box.say(standDown, at: tap(0))
    box.heard(.taken(at: hubTime(0)), of: try #require(box.next), last: 1, at: tap(1))
    box.saw(.call("1"), at: hubTime(0), last: 1, now: tap(5))
    #expect(box.next == nil)
    box.saw(.call("2"), at: nil, last: 1, now: tap(5))
    #expect(box.next == nil)
    box.saw(.call("1"), at: hubTime(-300), last: nil, now: tap(9))
    let again = try #require(box.next)
    #expect(again.statement == standDown && again.count == 1 && again.tap == tap(0))
    box.heard(.taken(at: hubTime(0)), of: again, last: 1, at: tap(10))
    box.saw(.call("1"), at: nil, last: 1, now: tap(12))
    #expect(box.next == nil)
}

@Test func whatIsWaitingWinsOverWhatTheHubLost() throws {
    var box = Outbox()
    box.say(coming, at: tap(0))
    box.heard(.taken(at: hubTime(0)), of: try #require(box.next), last: 1, at: tap(1))
    box.say(standDown, at: tap(2))
    box.saw(.call("1"), at: nil, last: nil, now: tap(3))
    #expect(box.unsent(.call("1")) == standDown)
    box.heard(.taken(at: hubTime(2)), of: try #require(box.next), last: 2, at: tap(4))
    #expect(box.next == nil)
}

@Test func aClosedCallTakesNoMore() throws {
    var box = Outbox()
    box.say(coming, at: tap(0))
    let change = try #require(box.next)
    let end = box.heard(.refused, of: change, last: nil, at: tap(1))
    #expect(end == .lost)
    #expect(box.next == nil)
}

@Test func afterADayItIsTooLate() {
    var box = Outbox()
    box.say(coming, at: tap(0))
    let early = box.dropOld(at: tap(3600)), late = box.dropOld(at: tap(86400))
    #expect(early.isEmpty && late == [coming])
    #expect(box.next == nil)
}

@Test func theAgeIsRightThroughSleepARestartAndASetClock() {
    #expect(Tap(boot: "a", clock: 10, wall: .distantFuture).age(at: tap(40)) == 30)
    #expect(tap(500).age(at: Tap(boot: "b", clock: 3, wall: Date(timeIntervalSince1970: 1_000_600))) == 100)
    #expect(tap(500).age(at: tap(3, boot: "b")) == 0)
    let now = Tap.now
    #expect(!now.boot.isEmpty && now.clock > 0 && now.age(at: .now) < 5)
}

@Test func signingOutKeepsOnlyTheCount() throws {
    var box = Outbox()
    box.say(coming, at: tap(0))
    box.forget()
    #expect(box.next == nil && box.count == 1)
    #expect(try JSONDecoder().decode(Outbox.self, from: JSONEncoder().encode(box)) == box)
}
