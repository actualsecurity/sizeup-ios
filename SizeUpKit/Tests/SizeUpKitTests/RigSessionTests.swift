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

    func send() throws(HubFailure) -> (share: Bool, reason: String) {
        sends += 1
        guard isReachable else { throw .unreachable }
        return (true, "on_call")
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
    await settle()
    #expect(await hub.reads == 1)
    #expect(await hub.sends == 0)
    #expect(session.share.isReading)
    await hub.set(rig(false, reason: "in_quarters"))
    clock.now = start + 520
    session.tick()
    await settle()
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

private extension Hub { func set(_ new: MyRig) { reading = new } }
