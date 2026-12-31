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
        var consent: @Sendable (Bool, Int?) async throws(HubFailure) -> (consent: RigConsent?, rig: MyRig?, asOf: Date)
        var signs: @Sendable () async throws(HubFailure) -> Bool

        public init(tell: @escaping @Sendable (Bool) async throws(HubFailure) -> (rig: MyRig?, asOf: Date),
                    send: @escaping @Sendable (RigFix, TimeInterval) async throws(HubFailure) -> RigReply,
                    read: @escaping @Sendable () async throws(HubFailure) -> (rig: MyRig?, asOf: Date),
                    remove: @escaping @Sendable () async throws(HubFailure) -> (rig: MyRig?, asOf: Date) = { () throws(HubFailure) in throw .notServed },
                    consent: @escaping @Sendable (Bool, Int?) async throws(HubFailure) -> (consent: RigConsent?, rig: MyRig?, asOf: Date) = { _, _ throws(HubFailure) in throw .notServed },
                    signs: @escaping @Sendable () async throws(HubFailure) -> Bool = { () throws(HubFailure) in throw .notServed }) {
            (self.tell, self.send, self.read, self.remove, self.consent, self.signs) = (tell, send, read, remove, consent, signs)
        }

        public init(_ client: HubClient) {
            self.init(tell: { inRig throws(HubFailure) in try await client.rigPhone(inRig: inRig) },
                      send: { fix, age throws(HubFailure) in try await client.send(fix, age: age) },
                      read: { () throws(HubFailure) in
                          let board = try await client.board()
                          if board.isMyRigUnread { throw .unexpected }  // (not "tied to no rig")
                          return (board.myRig, board.asOf)
                      },
                      remove: { () throws(HubFailure) in try await client.removeRigPhone() },
                      consent: { on, version throws(HubFailure) in try await client.rigSharing(on, version: version) },
                      signs: { () throws(HubFailure) in try await client.tellsRigBySigns() })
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
    /// Nil: nothing told since the app started, when the word of an earlier run may still be on the lock screen.
    @ObservationIgnored private var told: String??
    /// The hub has said something of the rig since the app started.
    @ObservationIgnored private var hasHeard = false
    /// This phone's person went with their rig to another call (#1401), or (nil) is no longer in it.
    @ObservationIgnored public var went: (RigAlong?) -> Void = { _ in }
    @ObservationIgnored private var toldAlong: RigAlong?
    /// The hub asks whether they are in the rig (#1482), or (nil) no longer does.
    @ObservationIgnored public var asks: (InRigAsk?) -> Void = { _ in }
    /// Nil: nothing told since the app started, when a question from before may still be on the lock screen.
    @ObservationIgnored private var toldAsk: InRigAsk??
    /// How long after "Responding with the rig" the hub is asked what became of it.
    @ObservationIgnored var looks: [Duration] = [.seconds(2), .seconds(5), .seconds(10), .seconds(30)]
    /// Keeps the app running until the closure it returns is called: once reading has stopped, iOS soon suspends it.
    @ObservationIgnored public var awake: () -> @MainActor () -> Void = { {} }
    /// How long after a read that failed with nothing left to tick, it is tried again.
    @ObservationIgnored var again: [Duration] = [.seconds(3), .seconds(7), .seconds(15)]
    /// Which sign-in: nothing asked before a `forget` is taken after it.
    @ObservationIgnored private var run = 0

    @ObservationIgnored private let hub: Hub?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var isSending = false
    @ObservationIgnored private var isAsking = false

    public init(hub: Hub?, held: RigHold? = nil, removing: RigRemoval? = nil, proved: String? = nil, wordAt: Date? = nil, now: @escaping () -> Date = { .now }) {
        (self.hub, self.now) = (hub, now)
        share = RigShare(held: held, removing: removing, proved: proved, wordAt: wordAt)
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
        tellShown()
        changed()
        await tell()
    }

    /// "Stop using this phone": reading stops at once; returns once the hub has it, or couldn't be told.
    public func remove() async {
        cantRemove = false
        share.removed(at: now())
        tellShown()
        changed()
        await tell()
    }

    /// The person's yes or no to sharing their location while responding. A no stops the reading at once and is owed
    /// to the hub until it has it.
    public func agree(_ on: Bool) async {
        cantRemove = false
        guard on else {
            share.removed(sharing: true, at: now())
            tellShown()
            changed()
            return await tell()
        }
        guard let hub, !share.isTelling else { return }
        share.isTelling = true
        let (tap, asked) = (share.taps, run)
        do throws(HubFailure) {
            let said = try await hub.consent(true, share.version)
            guard asked == run else { return }
            share.isTelling = false
            // (a tap made while it was on its way says otherwise)
            if tap == share.taps {
                share.agreed(said.rig, consent: said.consent, asOf: said.asOf, at: now())
                failure = nil
            }
        } catch {
            guard asked == run else { return }
            share.isTelling = false
            if tap == share.taps { failure = error }
        }
        tellShown()
        // (and that tap is told now)
        await tell()
    }

    public var knowsNewWords: Bool {
        get { share.knowsNewWords }
        set { if newValue != share.knowsNewWords { share.knowsNewWords = newValue } }
    }

    public var follows: Bool {
        get { share.follows }
        set { if newValue != share.follows { share.follows = newValue } }
    }

    /// `rig_signs`: false also while the hub hasn't said.
    public var signs: Bool {
        get { share.signs }
        set {
            guard newValue != share.signs else { return }
            if newValue { share.goBySigns(at: now()) } else { share.signs = false }
            tellShown()
            changed()
        }
    }

    /// What came back with the person's own answer to a call.
    public func heard(withAnswer rig: MyRig, asOf: Date, sent: RigShare.Moment? = nil) {
        share.heard(withAnswer: rig, asOf: asOf, sent: sent, at: now())
        hasHeard = hasHeard || share.rig != nil
        tellShown()
        changed()
    }

    /// Where iOS last knew the phone to be, as the reading starts.
    public func lastKnown(_ fix: RigFix) {
        share.lastKnown(fix, at: now())
        if share.signs { tick() }
    }

    /// Their "Responding with the rig", just said. The hub takes a place for it only within a couple of minutes, so the
    /// rig is asked for now rather than at the next read of the board.
    public func saidWithRig(_ unit: String, call: SizeUp.ID) async {
        share.saidWithRig(unit, call: call)
        guard let hub else { return }
        let asked = run
        for wait in looks {
            try? await Task.sleep(for: wait)
            guard asked == run else { return }
            let sent = share.moment
            if let said = try? await hub.read(), asked == run {
                heard(said.rig, consent: share.consent, wording: share.wording, asOf: said.asOf, sent: sent)
                // (it is in it, or the hub has said why not)
                if said.rig?.unit == unit, said.rig?.phase == .inRig || share.notMoved != nil { return }
            }
        }
    }

    private func tellShown() {
        if share.along != toldAlong {
            toldAlong = share.along
            went(toldAlong)
        }
        if toldAsk == nil || toldAsk! != share.question {
            toldAsk = .some(share.question)
            asks(share.question)
        }
        let word = share.shownAs
        if told == nil, word == nil {
            // (one left by an earlier run stays for as long as it is true)
            guard share.signs, hasHeard, !(share.isRig && share.isSending) else { return }
        }
        guard told == nil || told! != word else { return }
        told = .some(word)
        shown(word)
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
        let asked = run
        while asked == run, share.isTelling {
            share.weigh(at: now())
            let tap = share.taps
            if let owed = share.removing {
                do throws(HubFailure) {
                    if owed == .sharing {
                        let said = try await hub.consent(false, share.version)
                        guard asked == run else { return }
                        if share.confirmedRemoval(tap: tap, said.rig, consent: said.consent, asOf: said.asOf, at: now()) { failure = nil }
                    } else {
                        let said = try await hub.remove()
                        guard asked == run else { return }
                        if share.confirmedRemoval(tap: tap, said.rig, asOf: said.asOf, at: now()) { failure = nil }
                    }
                } catch {
                    guard asked == run else { return }
                    if tap == share.taps {
                        (cantRemove, failure) = (error == .notServed && owed != .sharing, error == .notServed ? nil : error)
                        share.unremoved(tap: tap, isPossible: error != .notServed, at: now())
                    }
                }
                continue
            }
            guard let inRig = share.pending else { break }
            do throws(HubFailure) {
                let said = try await hub.tell(inRig)
                guard asked == run else { return }
                if share.confirmed(tap: tap, said.rig, asOf: said.asOf, at: now()) { failure = nil }
            } catch {
                guard asked == run else { return }
                if tap == share.taps {
                    failure = error
                    share.unconfirmed(tap: tap)
                }
            }
        }
        guard asked == run else { return }
        share.isTelling = false
        tellShown()
        changed()
    }

    /// What a read of the board said of the rig; `sent`: the share's moment as it was asked.
    public func heard(_ rig: MyRig?, consent: RigConsent? = nil, wording: SharingWording? = nil, asOf: Date, sent: RigShare.Moment? = nil) {
        share.heard(consent: consent, wording: wording, asOf: asOf, sent: sent)
        if share.heard(rig, asOf: asOf, sent: sent, at: now()) { share.readBoard() }
        hasHeard = true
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
        tellShown()
        if share.isReading != was { changed() }
        guard let hub else { return }
        if !isSending, let due = share.due(at: now()) {
            isSending = true
            let (tap, asked, sent) = (share.taps, run, share.moment)
            Task {
                defer { isSending = false }
                do throws(HubFailure) {
                    let said = try await hub.send(due.fix, due.age)
                    guard asked == run else { return }
                    if tap != share.taps {
                        // (from before the tap, whose own answer may not come)
                        if !said.share, share.isSending { share.wantBoard() }
                    } else if share.answered(share: said.share, reason: said.reason, kept: said.kept, phase: said.phase, asks: said.asks, isYesKept: said.isYesKept,
                                             unitID: said.unitID, ownCar: said.ownCar,
                                             asOf: said.asOf, sent: sent, at: now()) {
                        share.onCall(said.rigCall)
                    }
                    tellShown()
                    // (now: after a stop nothing ticks)
                    if share.wantsBoard { askIfDue() }
                    // (before the next place goes: with the flag off, one that is taken would say "You're in" again)
                    if share.doubtsSigns, let on = try? await hub.signs(), asked == run { signs = on }
                } catch {
                    if asked == run { share.unsent(due.fix, at: now()) }
                    // (busy or out of reach: the next one is sent. A hub that won't take them at all: stop.)
                    if asked == run, [.notServed, .signInNeeded, .accountInactive, .notAllowed].contains(error) {
                        share.heard(nil, at: now())
                        tellShown()
                    }
                }
                changed()
            }
        } else {
            askIfDue()
        }
    }

    private func askIfDue() {
        guard let hub, !isAsking, share.shouldAsk(at: now()) else { return }
        isAsking = true
        let (tap, asked) = (share.taps, run)
        var sent = share.moment
        // (not reading: iOS may suspend the app before the hub has answered)
        let done = share.isReading ? nil : awake()
        Task {
            defer { done?() }
            var said = try? await hub.read()
            // (a stop was left out and nothing ticks: only trying again here clears it up)
            for wait in again where said == nil {
                guard asked == run, tap == share.taps, share.wantsBoard, !share.isReading else { break }
                try? await Task.sleep(for: wait)
                guard asked == run, tap == share.taps, share.wantsBoard, !share.isReading else { break }
                sent = share.moment
                said = try? await hub.read()
            }
            // (after a sign-out it is the next one's to hold and free)
            if asked == run { isAsking = false }
            guard let said, asked == run, tap == share.taps, !share.isLost else { return }
            if share.heard(said.rig, asOf: said.asOf, sent: sent, at: now()) { share.readBoard() }
            tellShown()
            changed()
            // (a stop came while this was on its way)
            if share.wantsBoard { askIfDue() }
        }
    }

    /// Signing out: the no still owed is tried once more. Nil when none is.
    /// It is on its way before this returns, so what is forgotten next doesn't take it back; waiting for it ends when
    /// it got there, or after `within`.
    public func lastWord(within: Duration = .seconds(3)) -> (@MainActor () async -> Void)? {
        guard let hub, share.removing == .sharing else { return nil }
        let (done, finish) = AsyncStream<Void>.makeStream()
        let version = share.version
        Task {
            _ = try? await hub.consent(false, version)
            finish.finish()
        }
        return {
            let limit = Task {
                try? await Task.sleep(for: within)
                finish.finish()
            }
            for await _ in done {}
            limit.cancel()
        }
    }

    /// Signed out: everything stops and nothing is kept.
    public func forget() {
        run += 1
        isAsking = false
        let location = share.location
        share = RigShare()
        share.location = location
        (failure, cantRemove) = (nil, false)
        tellShown()
        changed()
    }
}
