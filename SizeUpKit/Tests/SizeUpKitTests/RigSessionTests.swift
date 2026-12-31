import Foundation
import Testing
@testable import SizeUpKit

private let start = Date(timeIntervalSince1970: 1_767_225_800)

private func rig(_ share: Bool = true, phone: Bool? = true, reason: String = "on_call") -> MyRig {
    MyRig(unit: "E99", isShared: share, isThisPhone: phone, reason: reason)
}

private let here = RigFix(latitude: 10, longitude: 20, time: start, accuracy: 8)

/// A hub that does what the test says: unreachable, or slow to answer.
private actor Hub {
    var isReachable = true
    var told: [Bool] = []
    var sends = 0, reads = 0
    var reading = rig()
    private var waiting: CheckedContinuation<Void, Never>?
    private var holdsNext = false

    func unreachable(_ on: Bool = true) { isReachable = !on }
    func holdNext() { holdsNext = true }
    func letGo() { waiting?.resume(); waiting = nil }
    var isHolding: Bool { waiting != nil }

    func tell(_ inRig: Bool) async throws(HubFailure) -> (rig: MyRig?, asOf: Date) {
        told.append(inRig)
        if holdsNext {
            holdsNext = false
            await withCheckedContinuation { waiting = $0 }
        }
        guard isReachable else { throw .unreachable }
        return (inRig ? rig() : rig(false, reason: "not_in_rig"), start)
    }

    func send() throws(HubFailure) -> RigReply {
        sends += 1
        guard isReachable else { throw .unreachable }
        return RigReply(share: true, reason: "on_call")
    }

    func read() throws(HubFailure) -> (rig: MyRig?, asOf: Date) {
        reads += 1
        guard isReachable else { throw .unreachable }
        return (reading, start)
    }
}

@MainActor private final class Clock { var now = start }

@MainActor private func session(_ hub: Hub, _ clock: Clock) -> RigSession {
    RigSession(hub: .init(tell: { inRig throws(HubFailure) in try await hub.tell(inRig) },
                          send: { _, _ throws(HubFailure) in try await hub.send() },
                          read: { () throws(HubFailure) in try await hub.read() }),
               now: { clock.now })
}

private func settle() async { for _ in 0..<50 { await Task.yield() }; try? await Task.sleep(for: .milliseconds(20)) }

/// For what should happen: waited for as long as a slow machine takes over it.
@MainActor private func until(_ what: () async -> Bool) async {
    for _ in 0..<500 {
        if await what() { return }
        try? await Task.sleep(for: .milliseconds(10))
    }
}

@Test @MainActor func tenMinutesWithoutAnAnswerStopsTheReading() async {
    let (hub, clock) = (Hub(), Clock())
    let session = session(hub, clock)
    session.location = .granted
    session.heard(rig(), asOf: start)
    await hub.unreachable()
    session.saw(here)
    await settle()
    clock.now = start + 599
    session.tick()
    #expect(session.share.isReading)
    clock.now = start + 600
    session.tick()
    #expect(!session.share.isReading && session.share.isLost)
    // (only a fresh read of the rig starts it again)
    session.heard(rig(), asOf: start + 700)
    #expect(session.share.isReading && !session.share.isLost)
}

@Test @MainActor func aStillRigAsksTheHubAndHearsStop() async {
    let (hub, clock) = (Hub(), Clock())
    let session = session(hub, clock)
    session.location = .granted
    session.heard(rig(), asOf: start)
    clock.now = start + 400                  // no place at all, or one too old to send
    session.tick()
    await until { await hub.reads == 1 }
    #expect(await hub.reads == 1)
    #expect(await hub.sends == 0)
    #expect(session.share.isReading)
    await hub.set(rig(false, reason: "in_quarters"))
    clock.now = start + 520
    session.tick()
    await until { !session.share.isReading }
    #expect(!session.share.isReading && !session.share.isLost)
}

@Test @MainActor func aShareNotYetAllowedIsNotSharing() {
    let session = session(Hub(), Clock())
    session.heard(rig(), asOf: start)
    #expect(session.share.isSending && session.share.location == .unasked && !session.share.isReading)
    session.location = .granted
    #expect(session.share.isReading)
}

@Test @MainActor func aLateAnswerToAnEarlierTapNeverUndoesTheLast() async {
    let (hub, clock) = (Hub(), Clock())
    let session = session(hub, clock)
    session.location = .granted
    session.heard(rig(phone: nil), asOf: start - 10)
    await hub.holdNext()
    let first = Task { await session.say(inRig: true) }
    while await !hub.isHolding { await Task.yield() }
    await session.say(inRig: false)
    // (a read made meanwhile doesn't lift the hold either)
    session.heard(rig(false, reason: "not_in_rig"), asOf: start - 5)
    #expect(session.share.isHeld)
    await hub.letGo()
    await first.value
    #expect(await hub.told == [true, false])
    #expect(!session.share.isSending && session.share.pending == nil)
    // (nor one read before the hub had the tap)
    session.heard(rig(), asOf: start - 1)
    #expect(!session.share.isSending)
}

@Test @MainActor func notInTheRigIsSaidAgainUntilTheHubHasIt() async {
    let (hub, clock) = (Hub(), Clock())
    let session = session(hub, clock)
    session.location = .granted
    session.heard(rig(), asOf: start)
    await hub.unreachable()
    await session.say(inRig: false)
    var pauses = 0
    await session.insist { pauses += 1; if pauses == 2 { await hub.unreachable(false) } }
    #expect(await hub.told == [false, false, false])
    #expect(session.share.pending == nil && pauses == 2)
}

private func on(_ calls: Set<SizeUp.ID>) -> MyRig {
    var mine = rig()
    mine.calls = calls
    return mine
}

/// "Not in the rig" tapped with no signal on a call, and the board read `after` seconds later.
@MainActor private func unsent(tappedOn: Set<SizeUp.ID>, readOn: Set<SizeUp.ID>, after: TimeInterval, isSaid: Bool = false) async -> (RigSession, [Bool]) {
    let (hub, clock) = (Hub(), Clock())
    let before = session(hub, clock)
    before.location = .granted
    before.heard(on(tappedOn), asOf: start)
    await hub.unreachable()
    await before.say(inRig: false)
    // (the app is closed, and opened again)
    let kept = try! JSONDecoder().decode(RigHold.self, from: JSONEncoder().encode(before.share.held))
    await hub.unreachable(false)
    clock.now = start + after
    let later = RigSession(hub: .init(tell: { inRig throws(HubFailure) in try await hub.tell(inRig) },
                                      send: { _, _ throws(HubFailure) in try await hub.send() },
                                      read: { () throws(HubFailure) in try await hub.read() }),
                           held: kept, now: { clock.now })
    later.location = .granted
    later.heard(on(readOn), asOf: clock.now)
    if isSaid { await until { await hub.told.count > 1 && !later.share.isSending } }
    await settle()
    return (later, Array(await hub.told.dropFirst()))
}

@Test @MainActor func anUnsentNotInTheRigIsStillSaidOnTheSameCall() async {
    for (after, call) in [(60.0, ["1042"] as Set), (7200, ["1042"])] {
        let (later, told) = await unsent(tappedOn: ["1042"], readOn: call, after: after, isSaid: true)
        #expect(told == [false])
        #expect(!later.share.isSending)
    }
}

@Test @MainActor func itIsNeverSaidOfTheNextCall() async {
    let (later, told) = await unsent(tappedOn: ["1042"], readOn: ["1043"], after: 60)
    #expect(told.isEmpty)
    #expect(later.share.isReading && later.share.held == nil)
}

@Test @MainActor func moreThanAnHourLaterAndNotSureItAsksNothingAndSharesNothing() async {
    let (later, told) = await unsent(tappedOn: ["1042"], readOn: [], after: 3601)
    #expect(told.isEmpty)
    #expect(later.share.isUnsure && !later.share.isSending && later.share.pending == nil)
    await later.say(inRig: true)
    #expect(later.share.isReading)
    let (soon, saidSoon) = await unsent(tappedOn: ["1042"], readOn: [], after: 3599, isSaid: true)
    #expect(saidSoon == [false] && !soon.share.isSending)
}

private extension Hub { func set(_ new: MyRig) { reading = new } }

@Test @MainActor func aPhoneTakenOffStopsReadingAtTheTapAndIsSaidUntilTheHubHasIt() async {
    actor Remover {
        var failure: HubFailure? = .unreachable
        var calls = 0
        func set(_ to: HubFailure?) { failure = to }
        func remove() throws(HubFailure) -> (rig: MyRig?, asOf: Date) {
            calls += 1
            if let failure { throw failure }
            return (rig(false, phone: nil), start)
        }
    }
    let (hub, clock, remover) = (Hub(), Clock(), Remover())
    let session = RigSession(hub: .init(tell: { inRig throws(HubFailure) in try await hub.tell(inRig) },
                                        send: { _, _ throws(HubFailure) in try await hub.send() },
                                        read: { () throws(HubFailure) in try await hub.read() },
                                        remove: { () throws(HubFailure) in try await remover.remove() }),
                             now: { clock.now })
    session.location = .granted
    session.heard(rig(), asOf: start)
    #expect(session.share.isReading)
    await session.remove()
    #expect(!session.share.isReading && session.share.removing == .own)
    // (the hub, not having heard, still wants places: none are sent)
    session.heard(rig(), asOf: start)
    #expect(!session.share.isSending)
    // (off the calls it is still owed)
    session.heard(rig(false, reason: "not_on_call"), asOf: start)
    #expect(session.share.removing == .own)
    await remover.set(nil)
    session.heard(rig(), asOf: start)
    await until { session.share.removing == nil }
    #expect(session.share.removing == nil && session.share.rig?.isThisPhone == nil)
}

@Test @MainActor func aHubThatCannotTakeThePhoneOffSaysSoAndSharingGoesOn() async {
    let (hub, clock) = (Hub(), Clock())
    let session = session(hub, clock)
    session.location = .granted
    session.heard(rig(), asOf: start)
    await session.remove()
    #expect(session.cantRemove && session.share.removing == nil && session.share.isReading)
}

@Test func anotherPhoneTakenOffIsOwedUntilNoneIsSet() {
    var share = RigShare()
    share.heard(rig(phone: false), at: start)
    share.removed(at: start)
    share.heard(rig(phone: false), at: start)
    #expect(share.removing == .other)
    share.heard(rig(phone: nil), at: start)
    #expect(share.removing == nil)
}

private func choice(_ phase: RigPhase?, asks: Bool = false, reason: String = "on_call") -> MyRig {
    var mine = rig(reason: reason)
    (mine.isChoice, mine.phase, mine.asks) = (true, phase, asks)
    return mine
}

@Test func aPersonIsToldOnlyWhenTheHubFindsThemInTheRig() {
    var share = RigShare()
    share.heard(choice(.atFirehouse), at: start)
    #expect(share.shownAs == nil)
    share.heard(choice(.inRig), at: start)
    #expect(share.shownAs == "E99")
    // (their own word needs no telling, and neither does standing by)
    share.heard(choice(.left), at: start)
    let tap = share.tapped(inRig: true, at: start)
    let isTaken = share.confirmed(tap: tap, choice(.inRig), asOf: start, at: start)
    #expect(isTaken)
    share.heard(choice(.inRig), at: start)
    #expect(share.shownAs == nil)
    var other = RigShare()
    other.heard(choice(.left), at: start)
    other.heard(choice(.inRig, reason: "standby"), at: start)
    #expect(other.shownAs == nil)
}

@Test func aTiedPhoneIsNotSaidToBeSharingUntilAPlaceIsTaken() {
    var share = RigShare()
    share.location = .granted
    share.heard(rig(), at: start)
    share.answered(share: true, reason: "on_call", kept: false, at: start)
    #expect(share.isReading && !share.isCounted)
    share.answered(share: true, reason: "on_call", at: start)
    #expect(share.isCounted)
    share.heard(rig(false, reason: "in_quarters"), at: start)
    #expect(!share.isCounted)
}

@Test @MainActor func aNoToSharingStopsReadingAtTheTapAndIsOwedUntilTheHubHasIt() async {
    actor Consent {
        var isDown = true
        var said: [Bool] = []
        func up() { isDown = false }
        func tell(_ on: Bool) throws(HubFailure) -> (consent: RigConsent?, rig: MyRig?, asOf: Date) {
            said.append(on)
            if isDown { throw .unreachable }
            return (on ? .on : .off, on ? choice(.onWay) : nil, start)
        }
    }
    let (hub, clock, consent) = (Hub(), Clock(), Consent())
    let session = RigSession(hub: .init(tell: { inRig throws(HubFailure) in try await hub.tell(inRig) },
                                        send: { _, _ throws(HubFailure) in try await hub.send() },
                                        read: { () throws(HubFailure) in try await hub.read() },
                                        consent: { on, _ throws(HubFailure) in try await consent.tell(on) }),
                             now: { clock.now })
    session.location = .granted
    session.heard(choice(.onWay), consent: .on, asOf: start)
    #expect(session.share.isReading)
    await session.agree(false)
    #expect(!session.share.isReading && session.share.removing == .sharing)
    // (a board with no rig in it, or with the old yes, drops nothing)
    session.heard(nil, consent: .on, asOf: start)
    #expect(session.share.removing == .sharing)
    await consent.up()
    session.heard(choice(.onWay), consent: .on, asOf: start)
    await until { session.share.removing == nil }
    #expect(session.share.consent == .off && !session.share.isReading)
    await session.agree(true)
    #expect(session.share.consent == .on && session.share.isReading)
}

@Test func inTheRigIsOfferedOnlyWhereTheHubUsesIt() {
    var share = RigShare()
    share.heard(choice(.atFirehouse), at: start)
    #expect(!share.offersIn)
    share.heard(choice(.left), at: start)
    #expect(share.offersIn)
    share.heard(choice(.atFirehouse, asks: true), at: start)
    #expect(share.offersIn)
    // (a tied rig: a tap counts only with the rig out)
    var tied = RigShare()
    var mine = rig()
    mine.isOut = false
    tied.heard(mine, at: start)
    #expect(!tied.offersIn)
    mine.isOut = true
    tied.heard(mine, at: start)
    #expect(tied.offersIn)
    // (an answer that didn't come with the board says nothing of it)
    tied.heard(rig(), at: start)
    #expect(tied.offersIn)
    tied.answered(share: true, reason: "on_call", at: start)
    #expect(!tied.offersIn)
}

@Test func theirWordCountsOnlyWhenTheHubTookIt() {
    var share = RigShare()
    share.heard(choice(.atFirehouse), at: start)
    let tap = share.tapped(inRig: true, at: start)
    let isTaken = share.confirmed(tap: tap, choice(.atFirehouse), asOf: start, at: start)
    #expect(isTaken)
    share.heard(choice(.inRig), at: start)
    #expect(share.shownAs == "E99")
}

@Test func aPhoneThatTakesOverFromStandingByIsTold() {
    var share = RigShare()
    share.heard(choice(.inRig, reason: "standby"), at: start)
    #expect(share.shownAs == nil)
    share.answered(share: true, reason: "on_call", phase: .inRig, at: start)
    #expect(share.shownAs == "E99")
    share.answered(share: true, reason: "standby", phase: .inRig, at: start)
    #expect(share.shownAs == nil)
}

/// A hub for the sharing's yes and no, which the test can hold back or take away.
private actor Sharing {
    var failure: HubFailure?
    var said: [Bool] = []
    private var holdsNext = false
    private var waiting: CheckedContinuation<Void, Never>?

    func fails(_ with: HubFailure?) { failure = with }
    func holdNext() { holdsNext = true }
    func letGo() { waiting?.resume(); waiting = nil }
    var isHolding: Bool { waiting != nil }

    func tell(_ on: Bool) async throws(HubFailure) -> (consent: RigConsent?, rig: MyRig?, asOf: Date) {
        said.append(on)
        if holdsNext {
            holdsNext = false
            await withCheckedContinuation { waiting = $0 }
        }
        if let failure { throw failure }
        return (on ? .on : .off, on ? choice(.inRig) : nil, start)
    }
}

@MainActor private func session(_ hub: Hub, _ sharing: Sharing) -> RigSession {
    RigSession(hub: .init(tell: { inRig throws(HubFailure) in try await hub.tell(inRig) },
                          send: { _, _ throws(HubFailure) in RigReply(share: false, reason: "not_on_call") },
                          read: { () throws(HubFailure) in try await hub.read() },
                          consent: { on, _ throws(HubFailure) in try await sharing.tell(on) }),
               now: { start })
}

@Test @MainActor func anOwedNoOutlivesNotInTheRigABoardWithoutTheFieldAndA404() async {
    let (hub, sharing) = (Hub(), Sharing())
    let session = session(hub, sharing)
    session.location = .granted
    session.heard(choice(.inRig), consent: .on, asOf: start)
    await sharing.fails(.unreachable)
    await session.agree(false)
    await session.say(inRig: false)
    #expect(session.share.removing == .sharing)
    session.heard(choice(.inRig), asOf: start)
    await settle()
    #expect(session.share.removing == .sharing && !session.share.isReading)
    await sharing.fails(.notServed)
    session.heard(choice(.inRig), consent: .on, asOf: start)
    await settle()
    #expect(session.share.removing == .sharing && !session.share.isReading)
}

@Test @MainActor func aYesAnsweredAfterSignOutOrANoIsDropped() async {
    for isSignOut in [true, false] {
        let (hub, sharing) = (Hub(), Sharing())
        let session = session(hub, sharing)
        session.location = .granted
        session.heard(nil, consent: .unasked, asOf: start)
        await sharing.holdNext()
        let yes = Task { await session.agree(true) }
        await until { await sharing.isHolding }
        if isSignOut { session.forget() } else { await session.agree(false) }
        await sharing.letGo()
        await yes.value
        #expect(!session.share.isReading && session.share.consent != .on)
        #expect(await sharing.said == (isSignOut ? [true] : [true, false]))
    }
}

@Test @MainActor func theWordThatThePhoneIsGivingItsPlaceGoesWhenItNoLongerDoes() async {
    for how in 0..<4 {
        let (hub, sharing) = (Hub(), Sharing())
        let session = session(hub, sharing)
        var word: [String?] = []
        session.shown = { word.append($0) }
        session.location = .granted
        session.heard(choice(.left), consent: .on, asOf: start)
        session.heard(choice(.inRig), consent: .on, asOf: start)
        #expect(word == ["E99"])
        await sharing.fails(.unreachable)
        switch how {
        case 0: await session.say(inRig: false)
        case 1: await session.agree(false)
        case 2: await session.remove()
        default:                              // the hub's answer to a place: share no more, and no phase
            session.saw(here)
            await until { !session.share.isSending }
            await settle()
        }
        #expect(word == ["E99", nil], "\(how)")
    }
}

@Test @MainActor func signingOutTriesTheOwedNoOnceAndNeverWaitsLong() async {
    let (hub, sharing) = (Hub(), Sharing())
    let session = session(hub, sharing)
    #expect(session.lastWord() == nil)
    await sharing.fails(.unreachable)
    await session.agree(false)
    await sharing.fails(nil)
    await session.lastWord()?()
    #expect(await sharing.said == [false, false])
    await sharing.holdNext()
    let word = session.lastWord(within: .milliseconds(50))
    #expect(word != nil)
    await word?()                              // returns though the hub never answers
    await sharing.letGo()
}

@Test(arguments: [("RS", true), ("OL", true), ("DP", false)])
func theBoardSaysWhetherATiedRigIsOut(status: String, isOut: Bool) async throws {
    var unit = try #require(fixture("Unit") as? [String: Any])
    (unit["id"], unit["status"], unit["incident_ids"]) = ("7", status, ["1042"])
    let board: [String: Any] = ["incidents": [], "units": [unit], "alarms": [], "server_time": start.timeIntervalSince1970,
                                "epoch": NSNull(), "rev": "0a1b2c3d4e5f6a7b",
                                "my_rig": ["unit_id": "7", "name": "E99", "share": true, "this_phone": true, "reason": "on_call"]]
    let fake = FakeHub(200, try JSONSerialization.data(withJSONObject: board))
    #expect(try await fake.client().board().myRig?.isOut == isOut)
}

private func riding(_ call: String?, asks: Bool = false, shared: Bool = true, reason: String = "on_call", phase: RigPhase = .inRig) -> MyRig {
    var rig = MyRig(unit: "E99", isShared: shared, isThisPhone: true, reason: reason)
    (rig.isChoice, rig.phase, rig.asks, rig.call) = (true, shared ? phase : nil, asks, call)
    return rig
}

/// Taken along with the rig (#1401): told once for the new call, and only where the hub takes people along.
@Test func aRigPutOnAnotherCallIsSaidOnce() {
    var share = RigShare()
    share.location = .granted
    share.follows = true
    let now = Date.now
    share.heard(riding("1"), at: now)
    #expect(share.along == nil)
    share.heard(riding("2"), at: now)
    #expect(share.along == RigAlong(unit: "E99", call: "2") && share.shownAs == nil)
    share.heard(riding("2"), at: now)
    #expect(share.along == RigAlong(unit: "E99", call: "2"))
    // Asked "Still in it?": the word stays. Out of it: it goes.
    share.heard(riding("2", asks: true, phase: .left), at: now)
    #expect(share.along != nil)
    share.heard(nil, at: now)
    #expect(share.along == nil)

    var old = RigShare()
    old.heard(riding("1"), at: now)
    old.heard(riding("2"), at: now)
    #expect(old.along == nil)
}

/// Their own "Responding with the rig" is no news to them, on the first call or the next.
@Test func theirOwnAnswerWithTheRigIsNotToldBack() {
    var share = RigShare()
    share.follows = true
    let now = Date.now
    share.saidWithRig("E99", call: "1")
    share.heard(riding("1", phase: .left), at: now)
    share.heard(riding("1"), at: now)
    #expect(share.shownAs == nil)
    share.saidWithRig("E99", call: "2")
    share.heard(riding("2"), at: now)
    #expect(share.along == nil && share.shownAs == nil)
}

@Test(arguments: ["too_far", "no_place"])
func aRigNotMovedIsSaid(_ reason: String) {
    var share = RigShare()
    share.heard(riding("1", shared: false, reason: reason), at: .now)
    #expect(share.notMoved?.unit == "E99" && share.notMoved?.why == reason)
    share.heard(riding("1", shared: false, reason: "in_quarters"), at: .now)
    #expect(share.notMoved == nil)
}

/// A tie is asked and told as a pick is (#1401).
@Test func aTiedPhoneApartFromItsRigIsAsked() {
    var share = RigShare()
    share.location = .granted
    let now = Date.now
    share.heard(MyRig(unit: "E99", isShared: true, isThisPhone: true, reason: "on_call"), at: now)
    #expect(share.rig?.asks == false)
    share.answered(share: true, reason: "on_call", kept: false, asks: true, at: now)
    #expect(share.rig?.asks == true)
    let offered = share.offersIn
    #expect(offered)
    share.answered(share: true, reason: "on_call", at: now)
    #expect(share.rig?.asks == false)
}

@Test(arguments: [true, false])
func aTiedPhoneTooFarIsToldOnItsOwnPhoneOnly(_ isThisPhone: Bool) {
    var share = RigShare()
    share.heard(MyRig(unit: "E99", isShared: false, isThisPhone: isThisPhone, reason: "too_far"), at: .now)
    #expect((share.notMoved?.why == "too_far") == isThisPhone)
}

private func inRig() -> (RigShare, Date) {
    var share = RigShare()
    share.location = .granted
    share.follows = true
    let now = Date.now
    share.heard(riding("1"), at: now)
    return (share, now)
}

/// The answer to a place says which call the rig is on: the board is read when that changes, and not otherwise.
@Test func theBoardIsReadWhenAPlaceAnswerNamesAnotherCall() {
    var (share, now) = inRig()
    func due(_ after: TimeInterval) -> Bool {
        share.answered(share: true, reason: "on_call", phase: .inRig, at: now.addingTimeInterval(after))
        return share.shouldAsk(at: now.addingTimeInterval(after))
    }
    share.onCall("1")
    var asked = due(300)
    #expect(!asked)
    share.onCall("2")
    asked = due(305)
    #expect(asked)
    // (not read: again after a little, not at every tick)
    asked = due(310)
    #expect(!asked)
    asked = due(316)
    #expect(asked)
    share.readBoard()
    share.onCall("2")
    asked = due(400)
    #expect(!asked)
    // (off every call is a change too)
    share.onCall(nil)
    asked = due(405)
    #expect(asked)
}

@Test func aHubThatNamesNoCallIsReadEveryTwoMinutes() {
    var (share, now) = inRig()
    func due(_ after: TimeInterval) -> Bool {
        share.answered(share: true, reason: "on_call", phase: .inRig, at: now.addingTimeInterval(after))
        share.onCall(nil)
        return share.shouldAsk(at: now.addingTimeInterval(after))
    }
    var asked = due(119)
    #expect(!asked)
    asked = due(121)
    #expect(asked)
    asked = due(180)
    #expect(!asked)
    asked = due(242)
    #expect(asked)
}
