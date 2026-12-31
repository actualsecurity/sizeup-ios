import Foundation
import Testing
@testable import SizeUpKit

private let start = Date(timeIntervalSince1970: 1_767_225_800)

private func rig(_ share: Bool = true, phone: Bool? = true, reason: String = "on_call") -> MyRig {
    MyRig(unit: "E99", isShared: share, isThisPhone: phone, reason: reason)
}

private func fix(_ after: TimeInterval, speed: Double = 10, accuracy: Double = 8) -> RigFix {
    RigFix(latitude: 10, longitude: 20, time: start + after, accuracy: accuracy, heading: 90, speed: speed)
}

private func sharing() -> RigShare {
    var share = RigShare()
    share.location = .granted
    share.heard(rig(), at: start)
    return share
}

@Test func nothingIsSentUnlessTheHubWantsThisPhone() {
    for said in [nil, rig(false, reason: "in_quarters"), rig(phone: false), rig(phone: nil)] {
        var share = RigShare()
        share.location = .granted
        share.heard(said, at: start)
        share.saw(fix(1))
        #expect(!share.isSending && share.due(at: start + 2) == nil)
    }
}

@Test func aPlaceFromBeforeTheShareWasSeenIsDropped() {
    var share = sharing()
    share.saw(fix(-1))
    #expect(share.due(at: start + 1) == nil)
    share.saw(fix(2))
    #expect(share.due(at: start + 5)?.age == 3)
    // (the same word again starts nothing over)
    share.heard(rig(), at: start + 60)
    share.saw(fix(20))
    #expect(share.due(at: start + 61) != nil)
}

@Test func aPlaceFromBeforeTheLastTapIsDropped() {
    var share = sharing()
    share.tapped(inRig: true, at: start + 100)
    share.saw(fix(99))
    #expect(share.due(at: start + 101) == nil)
    share.saw(fix(101))
    #expect(share.due(at: start + 102) != nil)
}

@Test func theAgeIsAsOfEachSendAndOldOnesStayHome() {
    var share = sharing()
    share.saw(fix(0, speed: 0))
    #expect(share.due(at: start + 1)?.age == 1)
    #expect(share.due(at: start + 20) == nil)                    // standing: every 30 s
    #expect(share.due(at: start + 31)?.age == 31)
    #expect(share.due(at: start + 400) == nil)
}

@Test func movingEveryFiveSecondsAndOnlyGoodPlaces() {
    var share = sharing()
    share.saw(fix(0))
    #expect(share.due(at: start) != nil && share.due(at: start + 4) == nil && share.due(at: start + 5) != nil)
    for bad in [fix(9, accuracy: 101), fix(9, accuracy: -1)] { share.saw(bad) }
    #expect(share.due(at: start + 11)?.fix.time == start)
}

@Test func notInTheRigStopsAtOnceWhateverTheHubStillSays() {
    var share = sharing()
    share.saw(fix(1))
    share.tapped(inRig: false, at: start + 2)
    #expect(!share.isSending && share.isHeld && share.due(at: start + 3) == nil)
    share.heard(rig(), at: start + 4)                            // (read before the hub had the word)
    #expect(!share.isSending)
    let took = share.confirmed(tap: share.taps, rig(false, reason: "not_in_rig"), asOf: start + 5, at: start + 5)
    #expect(took)
    #expect(!share.isHeld)
    share.heard(rig(), at: start + 600)                          // another call
    share.saw(fix(1))
    #expect(share.isSending && share.due(at: start + 601) == nil)
}

@Test func theAnswerToAPlaceStopsIt() {
    for (reason, phone) in [("in_quarters", true as Bool?), ("other_phone", false), ("no_phone", nil)] {
        var share = sharing()
        share.saw(fix(1))
        share.answered(share: false, reason: reason, at: start + 2)
        #expect(!share.isSending && share.rig?.isThisPhone == phone && share.due(at: start + 40) == nil)
    }
}

@Test func thePlaceIsSentAsTheSpecSaysAndTheTapAnswered() async throws {
    let fake = FakeHub(200, try JSONSerialization.data(withJSONObject: fixture("RigFixResult")))
    let said = try await fake.client().send(RigFix(latitude: 10, longitude: 20, time: start, accuracy: 8), age: 3)
    #expect(said.share && said.reason == "on_call")
    let body = try #require(try JSONSerialization.jsonObject(with: await fake.sent) as? [String: Any])
    let one = try #require((body["fixes"] as? [[String: Any]])?.first)
    #expect(Set(one.keys) == ["lat", "lon", "age_s", "accuracy"] && one["age_s"] as? Double == 3)    // unknown course and speed are left out
    let tap = FakeHub(200, try JSONSerialization.data(withJSONObject: fixture("RigPhoneResult")))
    var mine = MyRig(unit: "E99", isShared: true, isThisPhone: true, reason: "on_call")
    mine.unitID = "7"
    #expect(try await tap.client().rigPhone(inRig: true).rig == mine)
    await #expect(throws: HubFailure.busy) { try await FakeHub(503, Data(#"{"error": {"code": "updating", "message": "x"}}"#.utf8)).client().rigPhone(inRig: true) }
}

// -- a tied person shown in their own car --

private func tiedOnTheWay() -> MyRig {
    var mine = rig()
    (mine.isSharingOwnCar, mine.ownCar, mine.place) = (true, .onWay, "Example Engine Co. 1")
    return mine
}

@Test func aTiedPersonsNoAboutTheirOwnCarNeverStopsTheRig() {
    var share = RigShare()
    share.location = .granted
    share.heard(consent: .on)
    share.heard(tiedOnTheWay(), at: start)
    #expect(share.shownInOwnCar == .onWay && share.isReading)
    share.removed(sharing: true, at: start + 1)
    // (not shown any more, and still sending for the rig, with no hub to tell)
    #expect(share.shownInOwnCar == nil && share.removing == .sharing && share.isReading && !share.stopsRig)
    share.saw(fix(3))
    #expect(share.due(at: start + 4) != nil)
}

@Test func aNoStillStopsEveryoneElse() {
    var share = RigShare()
    share.location = .granted
    var car = rig()
    car.isSharingOwnCar = false            // a chief's car: the yes is what shares it
    share.heard(consent: .on)
    share.heard(car, at: start)
    share.removed(sharing: true, at: start + 1)
    #expect(share.stopsRig && !share.isSending)
}

@Test func anAnswerToAPlaceSaysWhetherTheyAreShown() {
    var share = RigShare()
    share.location = .granted
    share.heard(consent: .on)
    share.heard(tiedOnTheWay(), at: start)
    share.answered(share: true, reason: "on_call", kept: false, ownCar: .atFirehouse, at: start + 5)
    #expect(share.shownInOwnCar == .atFirehouse && !share.isCounted)
    share.answered(share: true, reason: "on_call", kept: false, at: start + 10)
    #expect(share.shownInOwnCar == nil)
}

@Test func aChangedTieIsAskedAboutAgainOnAPhoneThatHasAnswered() {
    var answered = RigAnswered(of: "")                 // (a yes or no from before the tie, or from an earlier version)
    var share = RigShare()
    share.heard(consent: .unasked)
    #expect(answered.covers(share))                    // (no tie: asked once, also if the hub should forget it)
    share.heard(tiedOnTheWay(), at: start)
    var looked = answered.look(share)                  // (nothing said for this tie yet: nothing to keep)
    #expect(!answered.covers(share) && !looked)
    share.heard(consent: .on)
    looked = answered.look(share)
    #expect(looked && answered.covers(share))
    share.heard(consent: .unasked)
    #expect(answered.covers(share))
    let other = RigAnswered(of: "another rig")
    #expect(!other.covers(share))
    #expect(RigAsk(share: share, isAnswered: other.covers(share), isAlways: false, isAllowOffered: false, isAlwaysOffered: false,
                   isOffClosed: false, isAlertsAsked: true, isQuiet: true) == .share)
}

@Test func anOlderHubSaysNothingOfOwnCars() {
    var share = sharing()
    share.removed(sharing: true, at: start + 1)
    #expect(share.stopsRig && share.shownInOwnCar == nil)
}

@Test func theListAsksAboutTheRigOnlyWhileThereIsACallItCanBeAbout() {
    func on(_ calls: Set<SizeUp.ID>, reason: String = "not_in_rig") -> MyRig {
        var said = rig(false, reason: reason)
        said.calls = calls
        return said
    }
    var share = RigShare()
    // (the board not read yet)
    #expect(!share.mayAskOfTheRig(isBoardFresh: false) && !share.mayAskOfTheRig(isBoardFresh: true))
    share.heard(on(["1"]), at: start)
    #expect(share.mayAskOfTheRig(isBoardFresh: true) && !share.mayAskOfTheRig(isBoardFresh: false))
    // (the call closed: the hub still says "not in the rig", and nothing is asked)
    share.heard(on([]), at: start + 60)
    #expect(!share.mayAskOfTheRig(isBoardFresh: true))
    // (the rig's next call)
    share.heard(on(["2"], reason: "on_call"), at: start + 3600)
    #expect(share.mayAskOfTheRig(isBoardFresh: true))
    // (a "not in the rig" not yet sent stands while the call does, and not after it)
    share.tapped(inRig: false, at: start + 3610)
    #expect(share.isHeld && share.mayAskOfTheRig(isBoardFresh: false))
    share.heard(on([]), at: start + 7200)
    #expect(!share.mayAskOfTheRig(isBoardFresh: true) && !share.mayAskOfTheRig(isBoardFresh: false))
}

@Test(arguments: [RigConsent.unasked, .on]) func whoIsAskedAboutSharingMayGetTheQuestionWithTheRig(consent: RigConsent) {
    var share = RigShare()
    share.heard(consent: consent)
    #expect(share.asksLocationWithRig)
}

/// Nil: the hub sent no `rig_sharing` for them. `off`: they said no.
@Test(arguments: [RigConsent?.none, .off]) func nobodyElseIsAskedByRespondingWithTheRig(consent: RigConsent?) {
    var share = RigShare()
    share.heard(consent: consent)
    #expect(!share.asksLocationWithRig)
}
