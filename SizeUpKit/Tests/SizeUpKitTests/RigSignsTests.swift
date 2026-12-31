import Foundation
import Testing
@testable import SizeUpKit

// Whose phone is the rig, by the signs (#1482). All places are invented.

private let start = Date(timeIntervalSince1970: 1_767_225_800)

private func tied(_ phase: RigPhase? = nil, asks: Bool = false, share: Bool = true, reason: String = "on_call", call: String? = "1042") -> MyRig {
    var rig = MyRig(unit: "E99", isShared: share, isThisPhone: true, reason: reason)
    (rig.phase, rig.asks, rig.call) = (phase, asks, call)
    return rig
}

private func picked(_ phase: RigPhase, asks: Bool = false, call: String? = "1042") -> MyRig {
    var rig = tied(phase, asks: asks, call: call)
    rig.isChoice = true
    return rig
}

/// Metres north of the made-up firehouse.
private func fix(_ metres: Double = 0, at seconds: TimeInterval, accuracy: Double = 8, speed: Double = -1) -> RigFix {
    RigFix(latitude: 10 + metres / 111_200, longitude: 20, time: start + seconds, accuracy: accuracy, speed: speed)
}

private func sharing(_ rig: MyRig? = nil, signs: Bool = true, proved: String? = nil, wordAt: Date? = nil) -> RigShare {
    var share = RigShare(proved: proved, wordAt: wordAt)
    (share.signs, share.location) = (signs, .granted)
    share.heard(consent: .on)
    if let rig { share.heard(rig, at: start) }
    return share
}

@Test func theLastKnownPlaceGoesFirstOnceAndWithItsTrueAge() throws {
    var share = sharing(picked(.onWay))
    #expect(share.wantsLastKnown)
    share.lastKnown(fix(at: -120), at: start)
    #expect(!share.wantsLastKnown)
    share.saw(fix(at: 1))
    let firstDue = share.due(at: start + 2)
    let first = try #require(firstDue)
    #expect(first.fix == fix(at: -120) && first.age == 122)
    // The present one is not held up by it.
    let nextDue = share.due(at: start + 2)
    let next = try #require(nextDue)
    #expect(next.fix == fix(at: 1) && next.age == 1)
    share.lastKnown(fix(at: -60), at: start + 3)
    let sent1 = share.due(at: start + 4)
    #expect(sent1 == nil)
    // Not again for the same share after a new start of the app, nor when it goes on to another call.
    var again = RigShare(proved: share.proved)
    (again.signs, again.location) = (true, .granted)
    again.heard(consent: .on)
    again.heard(picked(.atFirehouse), at: start + 60)
    #expect(!again.wantsLastKnown)
    again.heard(picked(.inRig, call: "1043"), at: start + 70)
    #expect(!again.wantsLastKnown)
    // For the next share, yes.
    again.heard(nil, at: start + 80)
    #expect(again.proved == nil)
    again.heard(picked(.onWay), at: start + 90)
    #expect(again.wantsLastKnown)
}

@Test(arguments: [(-301.0, 8.0), (-60, 51), (-60, -1), (5, 8)])
func aLastKnownPlaceThatProvesNothingIsNotSent(at: TimeInterval, accuracy: Double) {
    var share = sharing(tied())
    share.lastKnown(fix(at: at, accuracy: accuracy), at: start)
    let sent2 = share.due(at: start)
    #expect(sent2 == nil)
}

@Test func noLastKnownPlaceFromBeforeTheirWordOrWithoutAYesOrTheSigns() {
    var early = sharing(tied(), wordAt: start - 30)
    early.lastKnown(fix(at: -31), at: start)
    let sent3 = early.due(at: start)
    #expect(sent3 == nil)
    early.lastKnown(fix(at: -29), at: start)
    let sent4 = early.due(at: start)
    #expect(sent4?.age == 29)

    // The yes that starts the share: everything known is from before it.
    var asked = sharing()
    asked.heard(consent: .unasked)
    asked.agreed(picked(.onWay), consent: .on, asOf: start, at: start)
    asked.lastKnown(fix(at: -10), at: start)
    let sent5 = asked.due(at: start)
    #expect(asked.isReading && sent5 == nil)

    var unasked = sharing()
    unasked.heard(consent: .unasked)
    unasked.heard(picked(.onWay), at: start)
    #expect(!unasked.wantsLastKnown)
    var off = sharing(picked(.onWay), signs: false)
    off.lastKnown(fix(at: -10), at: start)
    let sent6 = off.due(at: start)
    #expect(sent6 == nil)
}

@Test func aLastKnownPlaceThatDidNotGetThereIsSentAgainAFewSecondsLater() throws {
    var share = sharing(tied())
    share.lastKnown(fix(at: -100), at: start)
    let firstDue = share.due(at: start)
    let first = try #require(firstDue)
    share.unsent(first.fix, at: start + 1)
    let sent7 = share.due(at: start + 2)
    #expect(sent7 == nil)
    let again = share.due(at: start + 6)
    #expect(again?.age == 106)
    share.unsent(first.fix, at: start + 7)
    let sent8 = share.due(at: start + 201)
    #expect(sent8 == nil)
}

@Test(arguments: [true, false])
func pullingOutWithNoSpeedKnownIsMovingWithTheSigns(_ signs: Bool) {
    var share = sharing(tied(), signs: signs)
    share.saw(fix(at: 1))
    let sent9 = share.due(at: start + 1)
    #expect(sent9 != nil)
    share.saw(fix(49, at: 7))
    let sent10 = share.due(at: start + 7)
    #expect(sent10 == nil)
    share.saw(fix(60, at: 8))
    let due = share.due(at: start + 8)
    #expect((due != nil) == signs)
}

@Test func theRigThatComesBackWithTheAnswerIsSharedAtOnce() {
    var share = sharing()
    share.heard(withAnswer: picked(.onWay), asOf: start, at: start)
    #expect(share.isReading && share.wantsLastKnown)
    // (a board read just before the answer was at the hub)
    share.heard(nil, asOf: start - 1, at: start + 1)
    #expect(share.isReading)
    share.heard(nil, asOf: start + 5, at: start + 5)
    #expect(!share.isReading)
}

@Test func theAnswerStartsNothingWithoutTheSignsAYesOrThisPhone() {
    var off = sharing(signs: false)
    off.heard(withAnswer: picked(.onWay), asOf: start, at: start)
    #expect(off.rig == nil)
    var unasked = sharing()
    unasked.heard(consent: .unasked)
    unasked.heard(withAnswer: picked(.onWay), asOf: start, at: start)
    #expect(unasked.rig == nil)
    var other = sharing()
    var rig = tied()
    rig.isThisPhone = false
    other.heard(withAnswer: rig, asOf: start, at: start)
    #expect(other.rig == nil)
    // Nor with a no that hasn't reached the hub.
    var no = sharing()
    no.removed(sharing: true, at: start)
    no.heard(withAnswer: picked(.onWay), asOf: start + 1, at: start + 1)
    #expect(!no.isSending)
}

@Test func aTiedPhoneThatBecomesTheRigIsToldOnce() {
    var share = sharing(tied(.atFirehouse))
    #expect(!share.isRig && share.shownAs == nil)
    share.answered(share: true, reason: "on_call", kept: false, phase: .left, at: start + 10)
    share.answered(share: true, reason: "on_call", kept: true, phase: .inRig, at: start + 20)
    #expect(share.isRig && share.shownAs == "E99")
    share.answered(share: true, reason: "on_call", kept: true, phase: .inRig, at: start + 30)
    #expect(share.shownAs == "E99")
    share.answered(share: false, reason: "in_quarters", at: start + 40)
    #expect(!share.isRig && share.shownAs == nil)
    // After a new start of the app it was in the rig already.
    let again = sharing(tied(.inRig))
    #expect(again.isRig && again.shownAs == nil)
}

@Test func aHubWithoutPhasesForATieIsGoneByItsPlacesTaken() {
    var share = sharing(tied())
    #expect(!share.isRig && !share.offersIn)
    share.answered(share: true, reason: "on_call", kept: false, at: start + 10)
    share.answered(share: true, reason: "on_call", kept: true, at: start + 20)
    #expect(share.isRig && share.shownAs == "E99")
    // Taken at once after a new start of the app: nothing new.
    var again = sharing(tied())
    again.answered(share: true, reason: "on_call", kept: true, at: start + 10)
    #expect(again.isRig && again.shownAs == nil)
}

@Test func aPhaseLeftOutOfATieIsNotTheOneBefore() {
    var share = sharing(tied(.atFirehouse))
    share.answered(share: true, reason: "on_call", kept: false, at: start + 10)
    #expect(share.rig?.phase == nil && !share.isRig)
}

@Test func withoutTheSignsATieIsAsBefore() {
    var share = sharing(tied(.atFirehouse), signs: false)
    share.answered(share: true, reason: "on_call", kept: false, phase: .left, at: start + 10)
    share.answered(share: true, reason: "on_call", kept: true, phase: .inRig, at: start + 20)
    #expect(share.isCounted && !share.isRig && share.shownAs == nil && share.question == nil)
    share.answered(share: true, reason: "on_call", kept: true, asks: true, at: start + 30)
    #expect(share.question == nil && share.offersIn)
}

@Test(arguments: [true, false])
func theQuestionSaysStillOnlyToOneWhoWasInIt(_ isTied: Bool) {
    func rig(_ phase: RigPhase, asks: Bool = false) -> MyRig { isTied ? tied(phase, asks: asks) : picked(phase, asks: asks) }
    var share = sharing(rig(.atFirehouse))
    #expect(share.question == nil)
    share.heard(rig(.left, asks: true), at: start + 40)
    #expect(share.question == InRigAsk(unit: "E99", isStill: false) && share.offersIn)
    share.heard(rig(.inRig), at: start + 50)
    #expect(share.question == nil)
    share.heard(rig(.left, asks: true), at: start + 60)
    #expect(share.question == InRigAsk(unit: "E99", isStill: true))
    share.tapped(inRig: false, at: start + 61)
    #expect(share.question == nil)
}

/// A picked rig's phase says "in the rig" from the yes on, a tied one's doesn't.
@Test(arguments: [true, false])
func aYesWaitsUntilTheRigIsRespondingAndIsNotSaidToBeInIt(_ isTied: Bool) {
    func rig(asks: Bool = false, kept: Bool = false) -> MyRig {
        var rig = isTied ? tied(.left, asks: asks) : picked(kept ? .inRig : .left, asks: asks)
        rig.isYesKept = kept
        return rig
    }
    var share = sharing(rig(asks: true))
    let tap = share.tapped(inRig: true, at: start + 1)
    let isTaken = share.confirmed(tap: tap, rig(kept: true), asOf: start + 1, at: start + 1)
    #expect(isTaken && share.isYesWaiting && !share.isRig && !share.offersIn)
    #expect(share.question == nil && share.shownAs == nil)
    // From here its place is used: that is news.
    share.answered(share: true, reason: "on_call", phase: .inRig, at: start + 30)
    #expect(share.isRig && !share.isYesWaiting && share.shownAs == "E99")
    // Asked again: that yes no longer stands.
    share.heard(rig(asks: true), at: start + 40)
    #expect(!share.isYesWaiting && share.offersIn && share.shownAs == nil)
    // After a new start of the app it is known too, and nothing is announced.
    let again = sharing(rig(kept: true))
    #expect(again.isYesWaiting && !again.isRig && again.shownAs == nil)
}

@Test func aYesThatCountsAtOnceIsNotToldBack() {
    var share = sharing(picked(.left, asks: true))
    let tap = share.tapped(inRig: true, at: start + 1)
    let isTaken = share.confirmed(tap: tap, picked(.inRig), asOf: start + 1, at: start + 1)
    #expect(isTaken && share.isRig && share.shownAs == nil)
}

@Test @MainActor func theQuestionIsWithdrawnAsSoonAsItIsNoLongerAsked() {
    let session = RigSession(hub: nil, now: { start })
    var told: [InRigAsk?] = []
    session.asks = { told.append($0) }
    session.signs = true
    // (one left on the lock screen by an earlier run goes with the first word)
    #expect(told == [nil])
    session.heard(picked(.left, asks: true), consent: .on, asOf: start)
    session.heard(picked(.left, asks: true), consent: .on, asOf: start + 1)
    #expect(told == [nil, InRigAsk(unit: "E99", isStill: false)])
    session.heard(picked(.atFirehouse), consent: .on, asOf: start + 2)
    #expect(told.count == 3 && told.last == .some(nil))
    session.heard(picked(.left, asks: true), consent: .on, asOf: start + 3)
    #expect(told.count == 4)
    session.forget()
    #expect(told.count == 5 && told.last == .some(nil))
}

// What the review of the first version found, each as it happens.

/// It was in the rig, was asked and didn't answer, and the rig goes to another call without them.
@Test func aTiedPhoneThatWasInTheRigIsNotSaidToBeInItOnTheNextCall() {
    // By the answers to its places, and by the board.
    for byBoard in [false, true] {
        for hasLeft in [true, false] {
            var share = sharing(tied(.atFirehouse))
            func say(_ phase: RigPhase?, asks: Bool = false, kept: Bool = false, call: String = "1042", at seconds: TimeInterval) {
                if byBoard { share.heard(tied(phase, asks: asks, call: call), asOf: start + seconds, at: start + seconds) }
                share.answered(share: true, reason: "on_call", kept: kept, phase: phase, asks: asks, asOf: start + seconds, at: start + seconds)
            }
            say(.inRig, kept: true, at: 10)
            #expect(share.isRig && share.isCounted && share.shownAs == "E99")
            if hasLeft {
                say(.left, asks: true, at: 60)
                #expect(!share.isCounted && share.shownAs == nil && share.question != nil)
            }
            say(nil, call: "1043", at: 120)
            #expect(!share.isRig && !share.isCounted && share.shownAs == nil && share.question == nil)
            say(nil, call: "1043", at: 125)
            #expect(!share.isRig && share.shownAs == nil)
        }
    }
}

/// With an older hub, which gives a tie no phase: asked is enough.
@Test func aTiedPhoneThatWasAskedNoLongerCountsByThePlacesTakenBefore() {
    var share = sharing(tied())
    share.answered(share: true, reason: "on_call", kept: true, at: start + 10)
    share.answered(share: true, reason: "on_call", kept: false, asks: true, at: start + 20)
    share.answered(share: true, reason: "on_call", kept: false, at: start + 30)
    #expect(!share.isRig && share.shownAs == nil)
}

/// The last known place didn't get out for want of a signal, and waits; then they say something.
@Test func aPlaceThatWaitsIsNotSentAfterTheirWord() throws {
    func waiting() throws -> RigShare {
        var share = sharing(tied(.left))
        share.lastKnown(fix(at: -20), at: start)
        let due = share.due(at: start)
        share.unsent(try #require(due).fix, at: start + 1)
        return share
    }
    var control = try waiting()
    let kept = control.due(at: start + 20)
    #expect(kept?.fix == fix(at: -20))

    // "Not in the rig", then "I'm in the rig".
    var share = try waiting()
    share.tapped(inRig: false, at: start + 10)
    share.tapped(inRig: true, at: start + 12)
    let afterTaps = share.due(at: start + 20)
    #expect(share.isReading && afterTaps == nil)
    // Sharing off and on.
    share = try waiting()
    share.removed(sharing: true, at: start + 10)
    share.agreed(tied(.left), consent: .on, asOf: start + 12, at: start + 12)
    let afterSharing = share.due(at: start + 20)
    #expect(share.isReading && afterSharing == nil)
    // A yes alone.
    share = try waiting()
    share.saw(fix(at: 8))
    share.agreed(tied(.left), consent: .on, asOf: start + 12, at: start + 12)
    let afterYes = share.due(at: start + 20)
    #expect(share.isReading && afterYes == nil)
    share.saw(fix(at: 21))
    let new = share.due(at: start + 22)
    #expect(new?.fix == fix(at: 21))
}

/// A place is under way as they tap, and doesn't get there.
@Test func aPlaceUnderWayAtTheirWordIsNotKeptToBeSentAgain() throws {
    for isLastKnown in [true, false] {
        var share = sharing(tied(.left))
        share.lastKnown(fix(at: -20), at: start)
        var due = share.due(at: start)
        if !isLastKnown {
            share.saw(fix(at: 2))
            due = share.due(at: start + 2)
        }
        share.tapped(inRig: true, at: start + 3)
        share.unsent(try #require(due).fix, at: start + 4)
        let sent = share.due(at: start + 30)
        #expect(sent == nil)
    }
    // Nor is an ordinary one without a tap: the next one goes.
    var share = sharing(tied(.left))
    share.lastKnown(fix(at: -20), at: start)
    _ = share.due(at: start)
    share.saw(fix(at: 2))
    let due = share.due(at: start + 2)
    share.unsent(try #require(due).fix, at: start + 3)
    let sent = share.due(at: start + 9)
    #expect(sent == nil)
}

/// A hub whose answers wait until they are let go.
private actor SlowHub {
    var reply = RigReply(share: true, reason: "on_call")
    var said: MyRig?
    var fails = false, sent: [RigFix] = []
    private var isHolding = false, waiting: CheckedContinuation<Void, Never>?

    /// What the board says, and when by the hub's clock; nil: it can't be read.
    var board: (rig: MyRig?, asOf: Date)?, reads = 0

    func set(reply: RigReply) { self.reply = reply }
    func set(board: MyRig?, asOf: Date) { self.board = (board, asOf) }
    func read() throws(HubFailure) -> (rig: MyRig?, asOf: Date) {
        reads += 1
        guard let board else { throw .unreachable }
        return board
    }
    func set(said: MyRig?, fails: Bool = false) { (self.said, self.fails) = (said, fails) }
    func hold() { isHolding = true }
    func letGo() { isHolding = false; waiting?.resume(); waiting = nil }
    var isWaiting: Bool { waiting != nil }

    func take(_ fix: RigFix) async throws(HubFailure) -> RigReply {
        sent.append(fix)
        if isHolding { await withCheckedContinuation { waiting = $0 } }
        if fails { throw .unreachable }
        return reply
    }

    func tell() throws(HubFailure) -> (rig: MyRig?, asOf: Date) {
        if fails { throw .unreachable }
        return (said, start + 5)
    }
}

@MainActor private func session(_ hub: SlowHub, signs: Bool = true) -> RigSession {
    let session = RigSession(hub: .init(tell: { _ throws(HubFailure) in try await hub.tell() },
                                        send: { fix, _ throws(HubFailure) in try await hub.take(fix) },
                                        read: { () throws(HubFailure) in try await hub.read() },
                                        consent: { on, _ throws(HubFailure) in
                                            let said = try await hub.tell()
                                            return (on ? .on : .off, said.rig, said.asOf)
                                        }), now: { start + 4 })
    (session.location, session.signs) = (.granted, signs)
    return session
}

@MainActor private func until(_ what: () async -> Bool) async {
    for _ in 0..<500 {
        if await what() { return }
        try? await Task.sleep(for: .milliseconds(10))
    }
}

private func settled() async { try? await Task.sleep(for: .milliseconds(50)) }

@Test @MainActor func anAnswerAboutTheRigTheyHadBeforeIsNotTakenForTheNewOne() async {
    func rig(_ name: String, _ id: String, _ phase: RigPhase) -> MyRig {
        var rig = MyRig(unit: name, isShared: true, isThisPhone: true, reason: "on_call")
        (rig.unitID, rig.isChoice, rig.phase, rig.call) = (id, true, phase, "1042")
        return rig
    }
    let hub = SlowHub(), session = session(hub)
    var shown: [String?] = []
    session.shown = { shown.append($0) }
    session.heard(rig("E99", "5", .left), consent: .on, asOf: start)
    var reply = RigReply(share: true, reason: "on_call", phase: .inRig)
    (reply.unitID, reply.asOf) = ("5", start + 4)
    await hub.set(reply: reply)
    await hub.hold()
    session.saw(fix(at: 4))
    await until { await hub.isWaiting }
    #expect(await hub.isWaiting)
    session.heard(withAnswer: rig("L98", "6", .onWay), asOf: start + 3)
    await hub.letGo()
    await settled()
    #expect(session.share.rig?.unit == "L98" && session.share.rig?.phase == .onWay && !session.share.isRig)
    #expect(!shown.contains("L98") && !shown.contains("E99"))
}

@Test @MainActor func theWordOfAnEarlierRunGoesOnceItIsNoLongerTrue() {
    for isTied in [true, false] {
        let session = RigSession(hub: nil, now: { start })
        var shown: [String?] = []
        session.shown = { shown.append($0) }
        (session.location, session.signs) = (.granted, true)
        #expect(shown.isEmpty)
        // Still true: it stays.
        session.heard(isTied ? tied(.inRig) : picked(.inRig), consent: .on, asOf: start)
        #expect(shown.isEmpty)
        session.heard(isTied ? tied(.left, asks: true) : picked(.left, asks: true), consent: .on, asOf: start + 1)
        #expect(shown == [nil])
    }
    // Over while the app wasn't running.
    let session = RigSession(hub: nil, now: { start })
    var shown: [String?] = []
    session.shown = { shown.append($0) }
    session.signs = true
    session.heard(nil, consent: .on, asOf: start)
    session.heard(nil, consent: .on, asOf: start + 1)
    #expect(shown == [nil])
}

@Test func aBoardThatCrossesAnAnswerDoesNotTakeItBack() {
    var share = sharing(tied(.left))
    share.answered(share: true, reason: "on_call", phase: .inRig, asOf: start + 10, at: start + 11)
    #expect(share.shownAs == "E99")
    share.heard(tied(.left), asOf: start + 9, at: start + 12)
    #expect(share.isRig && share.shownAs == "E99")
    // Nor an answer a board.
    share.heard(tied(.left, asks: true), asOf: start + 20, at: start + 20)
    share.answered(share: true, reason: "on_call", phase: .inRig, asOf: start + 19, at: start + 21)
    #expect(!share.isRig && share.shownAs == nil && share.question != nil)
    // Without the signs, as before.
    var off = sharing(picked(.inRig), signs: false)
    off.answered(share: true, reason: "on_call", phase: .inRig, asOf: start + 10, at: start + 11)
    off.heard(picked(.left), asOf: start + 9, at: start + 12)
    #expect(off.rig?.phase == .left)
}

@Test(arguments: [true, false])
@MainActor func aYesThatDoesNotEndTheQuestionBringsItBack(_ isTaken: Bool) async {
    let hub = SlowHub(), session = session(hub)
    var told: [InRigAsk?] = []
    session.heard(picked(.left, asks: true), consent: .on, asOf: start)
    session.asks = { told.append($0) }
    await hub.set(said: picked(.left, asks: true), fails: !isTaken)
    await session.say(inRig: true)
    #expect(told == [nil, InRigAsk(unit: "E99", isStill: false)])
}

@Test @MainActor func theSignsTurnedOffWhileTheLastKnownPlaceIsUnderWay() async {
    let hub = SlowHub(), session = session(hub)
    session.heard(picked(.onWay), consent: .on, asOf: start)
    await hub.set(said: nil, fails: true)
    await hub.hold()
    session.lastKnown(fix(at: -20))
    await until { await hub.isWaiting }
    #expect(await hub.isWaiting && session.share.proved != nil)
    session.signs = false
    await hub.letGo()
    await settled()
    #expect(session.share.proved == nil)
    session.tick()
    await settled()
    #expect(await hub.sent.count == 1)
    session.signs = true
    session.tick()
    await settled()
    #expect(await hub.sent.count == 1)
}

@Test func theLastKnownPlaceIsSentWhenTheSignsBecomeKnownLater() {
    func early() -> RigShare {
        var share = sharing(picked(.onWay), signs: false)
        share.lastKnown(fix(at: -100), at: start)
        return share
    }
    var share = early()
    let before = share.due(at: start + 1)
    #expect(before == nil && share.proved == nil)
    share.goBySigns(at: start + 30)
    let due = share.due(at: start + 30)
    #expect(due?.age == 130 && share.proved != nil)
    // Too old by then, or from before their word, or that share is over.
    share = early()
    share.goBySigns(at: start + 201)
    let old = share.due(at: start + 201)
    #expect(old == nil)
    share = early()
    share.tapped(inRig: true, at: start + 5)
    share.goBySigns(at: start + 10)
    let said = share.due(at: start + 10)
    #expect(said == nil)
    share = early()
    share.heard(nil, at: start + 5)
    share.heard(picked(.onWay), at: start + 6)
    share.goBySigns(at: start + 10)
    let over = share.due(at: start + 10)
    #expect(over == nil)
}

/// "Don't share" with no signal, then "Share": also without the signs.
@Test(arguments: [true, false])
@MainActor func aNoThatNeverGotOutAndThenAYesGoesOnSending(_ signs: Bool) async {
    let hub = SlowHub(), session = session(hub, signs: signs)
    session.heard(picked(.onWay), consent: .on, asOf: start)
    await hub.set(said: nil, fails: true)
    await session.agree(false)
    #expect(!session.share.isReading)
    await hub.set(said: picked(.onWay))
    await session.agree(true)
    #expect(session.share.isReading)
    session.saw(fix(at: 3))                       // (from before the yes)
    session.saw(fix(at: 5))
    await until { await !hub.sent.isEmpty }
    #expect(await hub.sent == [fix(at: 5)])
}

// What the second look found.

private func unit(_ name: String, _ id: String, _ phase: RigPhase? = nil, isChoice: Bool = false, share: Bool = true) -> MyRig {
    var rig = MyRig(unit: name, isShared: share, isThisPhone: true, reason: "on_call")
    (rig.unitID, rig.isChoice, rig.phase, rig.call) = (id, isChoice, phase, "1042")
    return rig
}

private func reply(share: Bool, _ id: String?, phase: RigPhase? = nil, asOf: TimeInterval = 4) -> RigReply {
    var reply = RigReply(share: share, reason: share ? "on_call" : "not_on_call", kept: share, phase: phase)
    (reply.unitID, reply.asOf) = (id, start + asOf)
    return reply
}

/// The tie was moved to another rig, or a chief's pick is over, and the answer to a place is the first to say so.
@Test(arguments: [true, false], [true, false])
@MainActor func aStopThatNamesAnotherUnitStopsAtOnceAndTheBoardIsRead(_ signs: Bool, _ isChoice: Bool) async {
    let hub = SlowHub(), session = session(hub, signs: signs)
    session.heard(unit("E99", "5", .onWay, isChoice: isChoice), consent: .on, asOf: start)
    await hub.set(reply: reply(share: false, "6"))
    session.saw(fix(at: 4))
    await until { !session.share.isSending }
    #expect(!session.share.isSending && !session.share.isRig)
    await until { await hub.reads == 1 }
    #expect(await hub.reads == 1)
    // The board says which rig it is now, and whether that one is out.
    await hub.set(board: unit("L98", "6"), asOf: start + 5)
    session.heard(unit("E99", "5", .onWay, isChoice: isChoice), consent: .on, asOf: start + 6, sent: session.share.moment)
    session.saw(fix(at: 4))
    await until { session.share.rig?.unit == "L98" }
    #expect(session.share.rig?.unit == "L98" && session.share.isSending && session.share.shownAs == nil)
}

/// They changed their rig while a place was on its way: only an answer about the one before is over.
@Test(arguments: [true, false])
@MainActor func aStopForTheRigTheyHadBeforeDoesNotStopTheNewOne(_ signs: Bool) async {
    for (id, goesOn) in [("5", true), ("7", false)] {
        let hub = SlowHub(), session = session(hub, signs: signs)
        session.heard(unit("E99", "5", .left, isChoice: true), consent: .on, asOf: start)
        await hub.set(reply: reply(share: false, id))
        await hub.hold()
        session.saw(fix(at: 4))
        await until { await hub.isWaiting }
        session.heard(unit("L98", "6", .onWay, isChoice: true), consent: .on, asOf: start + 3)
        await hub.letGo()
        await until { await hub.reads == 1 }
        #expect(await hub.reads == 1)
        #expect(session.share.isSending == goesOn && session.share.rig?.unit == "L98", "\(id)")
    }
}

/// The rig's own phone, and an answer or a board that leaves the phase out.
@Test func aPhaseLeftOutLaterGoesByThePlace() {
    var share = sharing(tied(.atFirehouse))
    share.answered(share: true, reason: "on_call", phase: .inRig, at: start + 10)
    #expect(share.isRig && share.shownAs == "E99")
    share.answered(share: true, reason: "on_call", kept: true, at: start + 20)
    #expect(share.isRig && share.shownAs == "E99")
    share.heard(tied(), asOf: start + 25, at: start + 25)
    #expect(share.isRig && share.shownAs == "E99")
    share.answered(share: true, reason: "on_call", kept: false, at: start + 30)
    #expect(!share.isRig && share.shownAs == nil)
    share.heard(tied(), asOf: start + 35, at: start + 35)
    #expect(!share.isRig)
    // The hub no longer goes by the signs, and takes the places as it did before them.
    share.answered(share: true, reason: "on_call", kept: true, at: start + 40)
    #expect(share.isRig)

    // Known from the board alone.
    var read = sharing(tied(.inRig))
    read.heard(tied(), at: start + 10)
    #expect(read.isRig)
    // A question ends it, and a board without one doesn't bring it back.
    read.heard(tied(asks: true), at: start + 20)
    read.heard(tied(), at: start + 30)
    #expect(!read.isRig && read.shownAs == nil)
}

/// The hub's clock is set back by a quarter of an hour.
@Test(arguments: [true, false])
@MainActor func aStopIsHeardAfterTheHubsClockWasSetBack(_ byBoard: Bool) async {
    let hub = SlowHub(), session = session(hub)
    session.heard(tied(.left), consent: .on, asOf: start + 900)
    if byBoard {
        session.heard(tied(share: false), consent: .on, asOf: start, sent: session.share.moment)
    } else {
        await hub.set(reply: reply(share: false, nil, asOf: 0))
        session.saw(fix(at: 4))
        await until { !session.share.isSending }
    }
    #expect(!session.share.isSending)
}

/// The same after a tap, with the signs or not.
@Test(arguments: [true, false])
func aStopIsHeardAfterATapAndAClockSetBack(_ signs: Bool) {
    var share = sharing(picked(.left), signs: signs)
    let before = share.moment
    let tap = share.tapped(inRig: true, at: start + 1)
    let isTaken = share.confirmed(tap: tap, picked(.inRig), asOf: start + 900, at: start + 2)
    #expect(isTaken && share.isSending)
    // Asked before the hub had the tap: older, so it is over, and the board is read to be sure.
    share.heard(nil, asOf: start + 899, sent: before, at: start + 3)
    #expect(share.isSending && share.wantsBoard)
    let now = share.moment
    share.heard(consent: .off, asOf: start, sent: now)
    share.heard(nil, asOf: start, sent: now, at: start + 4)
    #expect(!share.isSending && !share.wantsBoard && share.consent == .off)
}

/// Two under way together are still put in order.
@Test func ofTwoUnderWayTogetherTheOlderIsLeftOut() {
    var share = sharing(tied(.left))
    let sent = share.moment
    share.heard(tied(.inRig), asOf: start + 10, sent: sent, at: start + 10)
    let isTaken = share.answered(share: true, reason: "on_call", kept: false, phase: .left, asOf: start + 9, sent: sent, at: start + 11)
    #expect(!isTaken && share.isRig && !share.wantsBoard)
    let isStopTaken = share.answered(share: false, reason: "in_quarters", asOf: start + 9, sent: sent, at: start + 12)
    #expect(!isStopTaken && share.isSending && share.wantsBoard)
    let isNewTaken = share.answered(share: false, reason: "in_quarters", asOf: start + 8, sent: share.moment, at: start + 13)
    #expect(isNewTaken && !share.isSending)
}
