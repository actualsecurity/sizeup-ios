import Foundation
import Observation

/// What this phone does with its rig's share: the taps, the places and the hub's answers, in whatever order they come back.
/// Reading the location and asking iOS for it are the app's (`RigSharer`).
@Observable @MainActor
public final class RigSession {
    public struct Hub: Sendable {
        var tell: @Sendable (Bool) async throws(HubFailure) -> (rig: MyRig?, asOf: Date)
        var send: @Sendable (RigFix, TimeInterval) async throws(HubFailure) -> RigReply
        var read: @Sendable () async throws(HubFailure) -> (rig: MyRig?, asOf: Date)
        var remove: @Sendable () async throws(HubFailure) -> (rig: MyRig?, asOf: Date)
        var consent: @Sendable (Bool) async throws(HubFailure) -> (consent: RigConsent?, rig: MyRig?, asOf: Date)

        public init(tell: @escaping @Sendable (Bool) async throws(HubFailure) -> (rig: MyRig?, asOf: Date),
                    send: @escaping @Sendable (RigFix, TimeInterval) async throws(HubFailure) -> RigReply,
                    read: @escaping @Sendable () async throws(HubFailure) -> (rig: MyRig?, asOf: Date),
                    remove: @escaping @Sendable () async throws(HubFailure) -> (rig: MyRig?, asOf: Date) = { () throws(HubFailure) in throw .notServed },
                    consent: @escaping @Sendable (Bool) async throws(HubFailure) -> (consent: RigConsent?, rig: MyRig?, asOf: Date) = { _ throws(HubFailure) in throw .notServed }) {
            (self.tell, self.send, self.read, self.remove, self.consent) = (tell, send, read, remove, consent)
        }

        public init(_ client: HubClient) {
            self.init(tell: { inRig throws(HubFailure) in try await client.rigPhone(inRig: inRig) },
                      send: { fix, age throws(HubFailure) in try await client.send(fix, age: age) },
                      read: { () throws(HubFailure) in
                          let board = try await client.board()
                          return (board.myRig, board.asOf)
                      },
                      remove: { () throws(HubFailure) in try await client.removeRigPhone() },
                      consent: { on throws(HubFailure) in try await client.rigSharing(on) })
        }
    }

    public private(set) var share: RigShare
    /// The last tap didn't reach the hub.
    public private(set) var failure: HubFailure?
    /// The hub can't take a phone off a rig.
    public private(set) var cantRemove = false
    public var isBusy: Bool { share.isTelling }
    /// Something that decides whether to read the location may have changed.
    @ObservationIgnored public var changed: () -> Void = {}
    /// This phone has started (a rig's name), or stopped (nil), being shown as the rig by the hub's own finding.
    @ObservationIgnored public var shown: (String?) -> Void = { _ in }
    @ObservationIgnored private var told: String?

    @ObservationIgnored private let hub: Hub?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var isSending = false
    @ObservationIgnored private var isAsking = false

    public init(hub: Hub?, held: RigHold? = nil, removing: RigRemoval? = nil, now: @escaping () -> Date = { .now }) {
        (self.hub, self.now) = (hub, now)
        share = RigShare(held: held, removing: removing)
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
        cantRemove = false
        share.tapped(inRig: inRig, at: now())
        changed()
        await tell()
    }

    /// "Stop using this phone": reading stops at once; returns once the hub has it, or couldn't be told.
    public func remove() async {
        cantRemove = false
        share.removed(at: now())
        changed()
        await tell()
    }

    /// The person's yes or no to sharing their location while responding. A no stops the reading at once and is owed
    /// to the hub until it has it.
    public func agree(_ on: Bool) async {
        cantRemove = false
        guard on else {
            share.removed(sharing: true, at: now())
            changed()
            return await tell()
        }
        guard let hub, !share.isTelling else { return }
        share.isTelling = true
        do throws(HubFailure) {
            let said = try await hub.consent(true)
            share.isTelling = false
            share.agreed(said.rig, consent: said.consent, asOf: said.asOf, at: now())
            failure = nil
        } catch {
            share.isTelling = false
            failure = error
        }
        changed()
    }

    private func tellShown() {
        guard share.shownAs != told else { return }
        told = share.shownAs
        shown(told)
    }

    /// What hasn't reached the hub and may not be dropped.
    private var isOwed: Bool { share.pending == false || share.removing != nil }

    /// Says "not in the rig", or "stop using this phone", again until the hub has it, a few times.
    public func insist(_ times: Int = 8, pause: () async -> Void) async {
        for _ in 0..<times where isOwed {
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
            let tap = share.taps
            if let owed = share.removing {
                do throws(HubFailure) {
                    if owed == .sharing {
                        let said = try await hub.consent(false)
                        if share.confirmedRemoval(tap: tap, said.rig, consent: said.consent, asOf: said.asOf, at: now()) { failure = nil }
                    } else {
                        let said = try await hub.remove()
                        if share.confirmedRemoval(tap: tap, said.rig, asOf: said.asOf, at: now()) { failure = nil }
                    }
                } catch {
                    if tap == share.taps {
                        (cantRemove, failure) = (error == .notServed, error == .notServed ? nil : error)
                        share.unremoved(tap: tap, isPossible: error != .notServed, at: now())
                    }
                }
                continue
            }
            guard let inRig = share.pending else { break }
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
    public func heard(_ rig: MyRig?, consent: RigConsent? = nil, asOf: Date) {
        share.heard(consent: consent, asOf: asOf)
        share.heard(rig, asOf: asOf, at: now())
        tellShown()
        // (said while the hub couldn't be reached: said again)
        if isOwed, !share.isTelling { Task { await tell() } }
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
                    share.answered(share: said.share, reason: said.reason, kept: said.kept, phase: said.phase, asks: said.asks, at: now())
                    tellShown()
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
                tellShown()
                changed()
            }
        }
    }

    /// Signed out: everything stops and nothing is kept.
    public func forget() {
        let location = share.location
        share = RigShare()
        share.location = location
        (failure, cantRemove) = (nil, false)
        tellShown()
        changed()
    }
}
