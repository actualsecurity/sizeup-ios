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
    share.tapped(inRig: true, at: start)
    share.heard(choice(.left), at: start)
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
                                        consent: { on throws(HubFailure) in try await consent.tell(on) }),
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
