import Foundation
import Observation

/// What this phone does with its rig's share: the taps, the places and the hub's answers, in whatever order they come back.
/// Reading the location and asking iOS for it are the app's (`RigSharer`).
@Observable @MainActor
public final class RigSession {
    public struct Hub: Sendable {
        var tell: @Sendable (Bool) async throws(HubFailure) -> (rig: MyRig?, asOf: Date)
        var send: @Sendable (RigFix, TimeInterval) async throws(HubFailure) -> (share: Bool, reason: String)
        var read: @Sendable () async throws(HubFailure) -> (rig: MyRig?, asOf: Date)

        public init(tell: @escaping @Sendable (Bool) async throws(HubFailure) -> (rig: MyRig?, asOf: Date),
                    send: @escaping @Sendable (RigFix, TimeInterval) async throws(HubFailure) -> (share: Bool, reason: String),
                    read: @escaping @Sendable () async throws(HubFailure) -> (rig: MyRig?, asOf: Date)) {
            (self.tell, self.send, self.read) = (tell, send, read)
        }

        public init(_ client: HubClient) {
            self.init(tell: { inRig throws(HubFailure) in try await client.rigPhone(inRig: inRig) },
                      send: { fix, age throws(HubFailure) in try await client.send(fix, age: age) },
                      read: { () throws(HubFailure) in
                          let board = try await client.board()
                          return (board.myRig, board.asOf)
                      })
        }
    }

    public private(set) var share: RigShare
    /// The last tap didn't reach the hub.
    public private(set) var failure: HubFailure?
    public var isBusy: Bool { share.isTelling }
    /// Something that decides whether to read the location may have changed.
    @ObservationIgnored public var changed: () -> Void = {}

    @ObservationIgnored private let hub: Hub?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var isSending = false
    @ObservationIgnored private var isAsking = false

    public init(hub: Hub?, held: RigHold? = nil, now: @escaping () -> Date = { .now }) {
        (self.hub, self.now) = (hub, now)
        share = RigShare(held: held)
    }

    public var location: RigLocation {
        get { share.location }
        set {
            guard newValue != share.location else { return }
            share.location = newValue
            changed()
        }
    }

    /// The person's tap; returns once the hub has their last one, or couldn't be told.
    public func say(inRig: Bool) async {
        share.tapped(inRig: inRig, at: now())
        changed()
        await tell()
    }

    /// Says "not in the rig" again until the hub has it, a few times.
    public func insist(_ times: Int = 8, pause: () async -> Void) async {
        for _ in 0..<times where share.pending == false {
            await pause()
            await tell()
        }
    }

    /// One tap at a time, so the hub is told them in the order they were made; an answer to all but the last is dropped.
    private func tell() async {
        guard let hub, !share.isTelling else { return }
        share.isTelling = true
        while share.isTelling {
            share.weigh(at: now())
            guard let inRig = share.pending else { break }
            let tap = share.taps
            do throws(HubFailure) {
                let said = try await hub.tell(inRig)
                if share.confirmed(tap: tap, said.rig, asOf: said.asOf, at: now()) { failure = nil }
            } catch {
                if tap == share.taps {
                    failure = error
                    share.unconfirmed(tap: tap)
                }
            }
        }
        share.isTelling = false
        changed()
    }

    /// What a read of the board said of the rig.
    public func heard(_ rig: MyRig?, asOf: Date) {
        share.heard(rig, asOf: asOf, at: now())
        // (said while the hub couldn't be reached: said again)
        if share.pending == false, !share.isTelling { Task { await tell() } }
        changed()
    }

    public func saw(_ fix: RigFix) {
        share.saw(fix)
        tick()
    }

    /// Every few seconds while reading, and at each new place.
    public func tick() {
        let was = share.isReading
        share.expire(at: now())
        if share.isReading != was { changed() }
        guard let hub else { return }
        if !isSending, let due = share.due(at: now()) {
            isSending = true
            let tap = share.taps
            Task {
                defer { isSending = false }
                do throws(HubFailure) {
                    let said = try await hub.send(due.fix, due.age)
                    guard tap == share.taps else { return }
                    share.answered(share: said.share, reason: said.reason, at: now())
                } catch {
                    // (busy or out of reach: the next one is sent. A hub that won't take them at all: stop.)
                    if [.notServed, .signInNeeded, .accountInactive, .notAllowed].contains(error) { share.heard(nil, at: now()) }
                }
                changed()
            }
        } else if !isAsking, share.shouldAsk(at: now()) {
            isAsking = true
            let tap = share.taps
            Task {
                defer { isAsking = false }
                guard let said = try? await hub.read(), tap == share.taps, !share.isLost else { return }
                share.heard(said.rig, asOf: said.asOf, at: now())
                changed()
            }
        }
    }

    /// Signed out: everything stops and nothing is kept.
    public func forget() {
        let location = share.location
        share = RigShare()
        share.location = location
        failure = nil
        changed()
    }
}
