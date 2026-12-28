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
    session.askAgain()
    #expect(told.count == 5)
    session.forget()
    #expect(told.count == 6 && told.last == .some(nil))
}
