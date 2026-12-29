import Foundation
import Testing
@testable import SizeUpKit

// Leftovers in how a phone is counted as the rig (#107). All places are invented.

private let start = Date(timeIntervalSince1970: 1_767_225_800)

private func rig(_ call: String = "1042", phase: RigPhase? = .inRig, choice: Bool = false, share: Bool = true) -> MyRig {
    var rig = MyRig(unit: "E99", isShared: share, isThisPhone: true, reason: share ? "on_call" : "in_quarters")
    (rig.phase, rig.call, rig.isChoice) = (phase, call, choice)
    return rig
}

/// Metres north of the made-up firehouse.
private func fix(_ metres: Double, at seconds: TimeInterval) -> RigFix {
    RigFix(latitude: 10 + metres / 111_200, longitude: 20, time: start + seconds, accuracy: 8)
}

/// Answers places in the order given, and reads the board as told: held back, out of reach, or with an older time.
private actor Hub {
    private var replies: [RigReply] = []
    private var board: (MyRig?, Date) = (nil, start)
    private var failures = 0
    private var holdsNext = false
    private var waiting: CheckedContinuation<Void, Never>?
    var sends = 0, reads = 0, flagReads = 0
    var flag = true

    func answer(_ with: RigReply) { replies.append(with) }
    func says(_ rig: MyRig?, asOf: Date) { board = (rig, asOf) }
    func fail(_ times: Int) { failures = times }
    func holdNext() { holdsNext = true }
    func letGo() { waiting?.resume(); waiting = nil }
    var isHolding: Bool { waiting != nil }
    /// The read held now, to be let go of apart from a later one.
    func takeHeld() -> CheckedContinuation<Void, Never>? { defer { waiting = nil }; return waiting }
    func flag(_ on: Bool) { flag = on }

    func send() -> RigReply {
        sends += 1
        return replies.isEmpty ? RigReply(share: true, reason: "on_call") : replies.removeFirst()
    }

    func read() async throws(HubFailure) -> (rig: MyRig?, asOf: Date) {
        reads += 1
        let said = board
        if holdsNext {
            holdsNext = false
            await withCheckedContinuation { waiting = $0 }
        }
        if failures > 0 {
            failures -= 1
            throw .unreachable
        }
        return said
    }

    func signs() -> Bool {
        flagReads += 1
        return flag
    }
}

@MainActor private final class Clock { var now = start }

@MainActor private func session(_ hub: Hub, _ clock: Clock) -> RigSession {
    let session = RigSession(hub: .init(tell: { _ throws(HubFailure) in throw .unreachable },
                                        send: { _, _ throws(HubFailure) in await hub.send() },
                                        read: { () throws(HubFailure) in try await hub.read() },
                                        signs: { () throws(HubFailure) in await hub.signs() }),
                             now: { clock.now })
    (session.signs, session.follows, session.location) = (true, true, .granted)
    return session
}

@MainActor private func until(_ what: () async -> Bool) async {
    for _ in 0..<500 {
        if await what() { return }
        try? await Task.sleep(for: .milliseconds(10))
    }
}

private func settle() async { for _ in 0..<50 { await Task.yield() }; try? await Task.sleep(for: .milliseconds(30)) }

/// One place, sent and answered.
@MainActor private func place(_ session: RigSession, _ hub: Hub, _ clock: Clock, _ metres: Double, at seconds: TimeInterval,
                              answer: RigReply) async {
    let before = await hub.sends
    await hub.answer(answer)
    clock.now = start + seconds
    session.saw(fix(metres, at: seconds))
    await until { await hub.sends == before + 1 }
    await settle()
}

private func onCall(_ call: String, at seconds: TimeInterval) -> RigReply {
    var reply = RigReply(share: true, reason: "on_call", phase: .inRig, rigCall: call)
    reply.asOf = start + seconds
    return reply
}

/// The rig went on to another call; the board that crossed the answer saying so is dropped, and another one is read.
@Test @MainActor func aBoardDroppedForANewerAnswerDoesNotCountAsRead() async {
    for isItsOwnRead in [false, true] {
        let (hub, clock) = (Hub(), Clock())
        let session = session(hub, clock)
        session.heard(rig(choice: true), consent: .on, asOf: start)
        let sent = session.share.moment
        await place(session, hub, clock, 0, at: 1, answer: onCall("1043", at: 10))
        #expect(await hub.reads == 0)
        await hub.says(rig(choice: true), asOf: start + 5)
        if isItsOwnRead {
            // (the session's own read, crossed by a second answer)
            await hub.holdNext()
            session.tick()
            await until { await hub.isHolding }
            await place(session, hub, clock, 100, at: 7, answer: onCall("1043", at: 20))
            await hub.letGo()
            await settle()
        } else {
            session.heard(rig(choice: true), asOf: start + 5, sent: sent)
        }
        let before = await hub.reads
        clock.now = start + 30
        session.tick()
        await until { await hub.reads == before + 1 }
        #expect(await hub.reads == before + 1, "\(isItsOwnRead)")
    }
}

/// `rig_signs` turned off at the hub during a share: the word goes once and doesn't come back.
@Test(arguments: [false, true])
func theFlagTurnedOffDoesNotTakeTheWordAwayAndSayItAgain(_ isStillOn: Bool) async {
    await flagCase(isStillOn)
}

@MainActor private func flagCase(_ isStillOn: Bool) async {
    let (hub, clock) = (Hub(), Clock())
    let session = session(hub, clock)
    var word: [String?] = []
    session.shown = { word.append($0) }
    await hub.flag(isStillOn)
    session.heard(rig(phase: .atFirehouse), consent: .on, asOf: start)
    await place(session, hub, clock, 0, at: 1, answer: RigReply(share: true, reason: "on_call", phase: .inRig))
    #expect(word == [nil, "E99"])
    await place(session, hub, clock, 100, at: 7, answer: RigReply(share: true, reason: "on_call", kept: false))
    await place(session, hub, clock, 200, at: 13, answer: RigReply(share: true, reason: "on_call"))
    #expect(word == (isStillOn ? [nil, "E99", nil, "E99"] : [nil, "E99", nil]))
    #expect(session.signs == isStillOn)
    #expect(await hub.flagReads == 1)
}

/// The hub's clock was set back, then they answered a call: the rig that comes with the answer is shared at once.
@Test @MainActor func theRigWithAnAnswerIsHeardAfterTheHubsClockWasSetBack() {
    let session = session(Hub(), Clock())
    session.heard(rig(share: false), consent: .on, asOf: start)
    let sent = session.share.moment
    session.heard(withAnswer: rig(), asOf: start - 3600, sent: sent)
    #expect(session.share.isReading)
}

/// Asked before a stop came in, and older than it: not taken.
@Test @MainActor func anOlderAnswerThatArrivesAfterAStopDoesNotUndoIt() {
    let session = session(Hub(), Clock())
    session.heard(rig(), consent: .on, asOf: start)
    let sent = session.share.moment
    session.heard(rig(share: false), asOf: start + 10)
    session.heard(withAnswer: rig(), asOf: start + 5, sent: sent)
    #expect(!session.share.isReading)
}

/// A stop that names another unit, and the one read after it fails with nothing left to tick: tried again, a few times.
@Test(arguments: [2, 99])
func theReadAfterAStopIsTriedAgain(_ failures: Int) async {
    await stopCase(failures)
}

@MainActor private func stopCase(_ failures: Int) async {
    let (hub, clock) = (Hub(), Clock())
    let session = session(hub, clock)
    var mine = rig()
    mine.unitID = "7"
    var held = 0, begun = 0
    session.awake = { begun += 1; held += 1; return { held -= 1 } }
    session.again = [.milliseconds(5), .milliseconds(5), .milliseconds(5)]
    session.heard(mine, consent: .on, asOf: start)
    await hub.says(nil, asOf: start + 10)
    await hub.fail(failures)
    var stop = RigReply(share: false, reason: "not_on_call")
    (stop.unitID, stop.asOf) = ("8", start + 5)
    await place(session, hub, clock, 0, at: 1, answer: stop)
    #expect(!session.share.isReading)
    let expected = failures == 2 ? 3 : 4
    await until { await hub.reads == expected && held == 0 }
    await settle()
    #expect(await hub.reads == expected)
    #expect(begun == 1 && held == 0)
    #expect((session.share.rig == nil) == (failures == 2))
    #expect(await hub.sends == 1)
}

/// An answer still on its way through a sign-out and the next sign-in: its rig is the person's before.
@Test @MainActor func anAnswerSentUnderAnEarlierSignInIsNeverTaken() {
    let session = session(Hub(), Clock())
    session.heard(rig(share: false), consent: .on, asOf: start)
    let sent = session.share.moment
    session.forget()
    (session.signs, session.location) = (true, .granted)
    session.heard(nil, consent: .on, asOf: start + 5)
    session.heard(withAnswer: rig(), asOf: start + 10, sent: sent)
    #expect(session.share.rig == nil && !session.share.isReading)
    // (one sent since is)
    session.heard(withAnswer: rig(), asOf: start + 11, sent: session.share.moment)
    #expect(session.share.isReading)
}

/// A read still under way at sign-out doesn't hold back the next sign-in's own, nor free it when it ends.
@Test @MainActor func aReadUnderWayAtSignOutDoesNotHoldTheNextOne() async {
    let (hub, clock) = (Hub(), Clock())
    let session = session(hub, clock)
    session.heard(rig(), consent: .on, asOf: start)
    await hub.holdNext()
    clock.now = start + 121
    session.tick()
    await until { await hub.isHolding }
    let old = await hub.takeHeld()
    session.forget()
    (session.signs, session.location) = (true, .granted)
    session.heard(rig(), consent: .on, asOf: start + 121)
    await hub.holdNext()
    clock.now = start + 250
    session.tick()
    await until { await hub.reads == 2 }
    #expect(await hub.reads == 2)
    // (the old one ends; the new one is still under way, so no third is asked)
    old?.resume()
    await settle()
    clock.now = start + 400
    session.tick()
    await settle()
    #expect(await hub.reads == 2)
    await hub.letGo()
}
