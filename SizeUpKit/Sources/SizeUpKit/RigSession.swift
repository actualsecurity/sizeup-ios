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

        var yes: @Sendable () async throws(HubFailure) -> (rig: MyRig?, asOf: Date)

        public init(tell: @escaping @Sendable (Bool) async throws(HubFailure) -> (rig: MyRig?, asOf: Date),
                    send: @escaping @Sendable (RigFix, TimeInterval) async throws(HubFailure) -> RigReply,
                    read: @escaping @Sendable () async throws(HubFailure) -> (rig: MyRig?, asOf: Date),
                    remove: @escaping @Sendable () async throws(HubFailure) -> (rig: MyRig?, asOf: Date) = { () throws(HubFailure) in throw .notServed },
                    consent: @escaping @Sendable (Bool) async throws(HubFailure) -> (consent: RigConsent?, rig: MyRig?, asOf: Date) = { _ throws(HubFailure) in throw .notServed },
                    yes: @escaping @Sendable () async throws(HubFailure) -> (rig: MyRig?, asOf: Date) = { () throws(HubFailure) in throw .notServed }) {
            (self.tell, self.send, self.read, self.remove, self.consent, self.yes) = (tell, send, read, remove, consent, yes)
        }

        public init(_ client: HubClient) {
            self.init(tell: { inRig throws(HubFailure) in try await client.rigPhone(inRig: inRig) },
                      send: { fix, age throws(HubFailure) in try await client.send(fix, age: age) },
                      read: { () throws(HubFailure) in
                          let board = try await client.board()
                          return (board.myRig, board.asOf)
                      },
                      remove: { () throws(HubFailure) in try await client.removeRigPhone() },
                      consent: { on throws(HubFailure) in try await client.rigSharing(on) },
                      yes: { () throws(HubFailure) in try await client.rigPhone(inRig: true, alreadyOut: true) })
        }
    }

    public private(set) var share: RigShare
    /// The last tap didn't reach the hub.
    public private(set) var failure: HubFailure?
    /// The hub can't take a phone off a rig.
    public private(set) var cantRemove = false
    /// Their yes to "Are you in <rig> now?" didn't reach the hub. It isn't kept.
    public private(set) var unsentYes: HubFailure?
    public var isBusy: Bool { share.isTelling }
    /// Something that decides whether to read the location may have changed.
    @ObservationIgnored public var changed: () -> Void = {}
    /// This phone has started (a rig's name), or stopped (nil), being shown as the rig by the hub's own finding.
    @ObservationIgnored public var shown: (String?) -> Void = { _ in }
    @ObservationIgnored private var told: String?
    /// The question for its own notification: what is asked, or nil when nothing is any more.
    @ObservationIgnored public var asked: (RigNo?) -> Void = { _ in }
    @ObservationIgnored private var isAsked = false
    @ObservationIgnored private var lastAsked: RigNo?
    /// A yes that couldn't go within this long is not sent: they may have left the rig.
    static let yesWithin: TimeInterval = 15
    /// Which sign-in: nothing asked before a `forget` is taken after it.
    @ObservationIgnored private var run = 0

    @ObservationIgnored private let hub: Hub?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var isSending = false
    @ObservationIgnored private var isAsking = false

    public init(hub: Hub?, held: RigHold? = nil, removing: RigRemoval? = nil, noes: [RigNo] = [], now: @escaping () -> Date = { .now }) {
        (self.hub, self.now) = (hub, now)
        share = RigShare(held: held, removing: removing, noes: noes)
    }

    public var location: RigLocation {
        get { share.location }
        set {
            guard newValue != share.location else { return }
            share.location = newValue
            tellShown()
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
            let said = try await hub.consent(true)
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

    /// The quiet "I'm in <rig>": nothing is sent, the question says first what a yes does.
    public func askMyself() {
        share.askMyself(at: now())
        unsentYes = nil
        changed()
    }

    /// "No": nothing is sent. It is remembered for that rig and call, and the offer stays, quietly.
    public func sayNo(_ question: RigNo) {
        share.saidNo(question)
        unsentYes = nil
        tellShown()
        changed()
    }

    /// The person's yes to "Are you in <rig> now?". Sent now or not at all: never kept, never said again, as they may
    /// have left the rig by the time it got there. With no word of the offer (a notification woke the app) the hub is
    /// asked first. True: the hub has it.
    @discardableResult
    public func sayYes(_ unit: String) async -> Bool {
        guard let hub, !share.isTelling else { return false }
        let (tapped, run) = (now(), run)
        unsentYes = nil
        if share.offer == nil {
            do throws(HubFailure) {
                let said = try await hub.read()
                guard run == self.run else { return false }
                share.heard(said.rig, asOf: said.asOf, at: now())
            } catch {
                guard run == self.run else { return false }
                unsentYes = error
                return false
            }
        }
        guard share.rig?.unit == unit, share.offer == .ask || share.offer == .open, !share.isTelling,
              now().timeIntervalSince(tapped) <= Self.yesWithin, !Task.isCancelled else {
            tellShown()
            changed()
            return false
        }
        let tap = share.saidYes()
        share.isTelling = true
        var isTaken = false
        do throws(HubFailure) {
            let said = try await hub.yes()
            guard run == self.run else { return false }
            share.taken(tap: tap, said.rig, asOf: said.asOf, at: now())
            (isTaken, failure) = (true, nil)
        } catch {
            guard run == self.run else { return false }
            if tap == share.taps { unsentYes = error }
        }
        share.isTelling = false
        tellShown()
        changed()
        // (a tap made while it was on its way is told now)
        await tell()
        return isTaken
    }

    private func tellShown() {
        tellAsked()
        if share.offer == nil, unsentYes != nil, share.rig?.offer == nil { unsentYes = nil }
        guard share.shownAs != told else { return }
        told = share.shownAs
        shown(told)
    }

    /// The question is put to them once for a rig and call, however often the offer comes and goes.
    private func tellAsked() {
        let question = share.offer == .ask ? share.rig.map { RigNo(unit: $0.unit, calls: share.calls, at: now()) } : nil
        if let question {
            isAsked = true
            if lastAsked?.covers(question.unit, question.calls) == true { return }
            lastAsked = question
            asked(question)
        } else if isAsked {
            isAsked = false
            asked(nil)
        }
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
                        let said = try await hub.consent(false)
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
        tellShown()
        if share.isReading != was { changed() }
        guard let hub else { return }
        if !isSending, let due = share.due(at: now()) {
            isSending = true
            let (tap, asked) = (share.taps, run)
            Task {
                defer { isSending = false }
                do throws(HubFailure) {
                    let said = try await hub.send(due.fix, due.age)
                    guard asked == run, tap == share.taps else { return }
                    share.answered(share: said.share, reason: said.reason, kept: said.kept, phase: said.phase, asks: said.asks, offer: said.offer, at: now())
                    tellShown()
                } catch {
                    // (busy or out of reach: the next one is sent. A hub that won't take them at all: stop.)
                    if asked == run, [.notServed, .signInNeeded, .accountInactive, .notAllowed].contains(error) {
                        share.heard(nil, at: now())
                        tellShown()
                    }
                }
                changed()
            }
        } else if !isAsking, share.shouldAsk(at: now()) {
            isAsking = true
            let (tap, asked) = (share.taps, run)
            Task {
                defer { isAsking = false }
                guard let said = try? await hub.read(), asked == run, tap == share.taps, !share.isLost else { return }
                share.heard(said.rig, asOf: said.asOf, at: now())
                tellShown()
                changed()
            }
        }
    }

    /// Signing out: the no still owed is tried once more. Nil when none is.
    /// It is on its way before this returns, so what is forgotten next doesn't take it back; waiting for it ends when
    /// it got there, or after `within`.
    public func lastWord(within: Duration = .seconds(3)) -> (@MainActor () async -> Void)? {
        guard let hub, share.removing == .sharing else { return nil }
        let (done, finish) = AsyncStream<Void>.makeStream()
        Task {
            _ = try? await hub.consent(false)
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
        let location = share.location
        share = RigShare()
        share.location = location
        (failure, cantRemove, unsentYes, lastAsked) = (nil, false, nil, nil)
        tellShown()
        changed()
    }
}
