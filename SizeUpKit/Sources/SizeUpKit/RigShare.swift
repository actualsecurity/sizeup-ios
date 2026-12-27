import Foundation

/// The person's own rig, as the hub has it (the snapshot's `my_rig`); there is none for a person tied to no rig.
public struct MyRig: Equatable, Sendable {
    public let unit: String
    /// The hub wants places now: the rig is on a call or on its way back.
    public var isShared: Bool
    /// Nil: no phone is set for the rig. False: another one is.
    public var isThisPhone: Bool?
    public var reason: String
    /// The calls the board shows the rig on; nil where the answer didn't come with the board.
    public var calls: Set<SizeUp.ID>? = nil
    /// The board has the rig en route or on scene; nil where the answer didn't come with the board.
    public var isOut: Bool? = nil
    /// A rig picked in an answer (#1380), not one an admin tied the person to.
    public var isChoice = false
    /// Of a choice only, as the hub decides it; nil: none, or a word this version doesn't know.
    public var phase: RigPhase? = nil
    /// The hub asks whether they are in it: of a choice "Are you in it?", and with a hub that takes people along "Still
    /// in it?", of a tie too.
    public var asks = false
    /// Of a choice: the firehouse they are going to or were at.
    public var place: String? = nil
    /// Of a choice: the call it was picked for.
    public var call: SizeUp.ID? = nil

    public init(unit: String, isShared: Bool, isThisPhone: Bool?, reason: String) {
        (self.unit, self.isShared, self.isThisPhone, self.reason) = (unit, isShared, isThisPhone, reason)
    }
}

/// What the hub says of a place sent to it. `kept` false with `share` true: not taken, go on.
public struct RigReply: Sendable {
    public let share: Bool
    public let reason: String
    public var kept = true
    public var phase: RigPhase? = nil
    public var asks = false
    /// The call the rig is on now; nil: none, or a hub that doesn't say.
    public var rigCall: SizeUp.ID? = nil

    public init(share: Bool, reason: String, kept: Bool = true, phase: RigPhase? = nil, asks: Bool = false, rigCall: SizeUp.ID? = nil) {
        (self.share, self.reason, self.kept, self.phase, self.asks, self.rigCall) = (share, reason, kept, phase, asks, rigCall)
    }
}

/// One place iOS gave.
public struct RigFix: Equatable, Sendable {
    public let latitude, longitude: Double
    public let time: Date
    /// Metres; negative: iOS says the place is worth nothing.
    public let accuracy: Double
    /// Degrees true and metres a second; negative: unknown.
    public let heading, speed: Double

    public init(latitude: Double, longitude: Double, time: Date, accuracy: Double, heading: Double = -1, speed: Double = -1) {
        (self.latitude, self.longitude, self.time, self.accuracy, self.heading, self.speed) = (latitude, longitude, time, accuracy, heading, speed)
    }
}

/// "Not in the rig", until the hub says the rig is no longer shared: kept across launches.
public struct RigHold: Codable, Equatable, Sendable {
    public let at: Date
    /// The calls the rig was on at the tap; empty when the app didn't know of one.
    public let calls: Set<SizeUp.ID>
    /// The hub never had it, and it may be another call by now: nothing is sent either way until the person says.
    public var isUnsure = false
}

public enum RigPhase: String, Sendable {
    case onWay = "on_way", atFirehouse = "at_firehouse", left, inRig = "in_rig"
}

/// The rig this phone is in was put on another call, and its person went with it (#1401).
public struct RigAlong: Equatable, Sendable {
    public let unit: String
    public let call: SizeUp.ID
}

/// Whether this phone shares its location while its person responds to a rig they picked; nil where they aren't asked.
public enum RigConsent: String, Sendable { case unasked, on, off }

/// "Stop using this phone", until the hub has it: kept across launches.
public enum RigRemoval: String, Sendable {
    /// This phone was the rig's, or it was the person's other one that they took off.
    case own, other
    /// "Don't share my location": the no to sharing for a rig picked in an answer.
    case sharing
}

/// Whether iOS lets this app read where the phone is.
public enum RigLocation: Equatable, Sendable { case unasked, off, imprecise, granted }

/// Which place may be sent, and when. Nothing is read or sent except while `isReading`.
public struct RigShare: Sendable {
    public private(set) var rig: MyRig?
    /// The person said they aren't in the rig and the hub hasn't confirmed it: nothing is sent whatever it says.
    public private(set) var held: RigHold?
    /// The person took a phone off the rig and the hub hasn't confirmed it: nothing is sent whatever it says.
    public private(set) var removing: RigRemoval?
    public private(set) var consent: RigConsent?
    /// Of a tied rig: the hub has taken a place of this share, which it does only from a phone that stands for the rig.
    public private(set) var isCounted = false
    /// The rig this phone has just started to be shown as by the hub's own finding, for whoever tells the person.
    public private(set) var shownAs: String?
    /// The person said themselves that they are in it: nothing to tell them.
    private var saidIn = false
    /// The hub takes people along with their rig (#1401): it offers "Responding with the rig".
    public var follows = false
    /// Taken along to another call, for whoever tells the person; nil once no longer in the rig.
    public private(set) var along: RigAlong?
    /// Their own "Responding with the rig": nothing to tell them of what it does.
    private var own: (unit: String, call: SizeUp.ID)?
    /// The call the answers to the places name; `saysCall` once one has named any.
    private var rigCall: SizeUp.ID?
    private var saysCall = false
    /// The rig is on another call than it was: the board has not been read since.
    private var isMoved = false
    /// Of a tied rig, as the last board had it.
    private var isOut = false
    /// The calls the last board showed the rig on.
    private var calls: Set<SizeUp.ID> = []
    /// The hub hasn't answered for too long while sharing: reading has stopped, as the phone can't learn that the share ended.
    public private(set) var isLost = false
    public var location = RigLocation.unasked
    /// The last tap the hub hasn't had yet: in the rig or not.
    public private(set) var pending: Bool?
    /// Which tap was the last: an answer to an earlier one, or to anything asked before it, is not taken.
    public private(set) var taps = 0
    /// A tap is on its way to the hub: nothing said meanwhile lifts the hold.
    public var isTelling = false
    private var tapAsOf: Date?
    private var answeredAt: Date?, askedAt: Date?
    /// No place taken before this is sent: when the share was first seen, or the person's last tap.
    private var since: Date?
    private var latest: RigFix?
    private var sentAt: Date?

    static let moving: TimeInterval = 5, stopped: TimeInterval = 30
    /// Without an answer for this long, reading stops.
    static let lost: TimeInterval = 600
    /// An unsent "not in the rig" whose call can't be told is good for this long.
    static let stale: TimeInterval = 3600
    /// A rig with no new place to send still asks the hub this often.
    static let ask: TimeInterval = 120
    static let retry: TimeInterval = 10
    static let oldest: TimeInterval = 300
    static let worst = 100.0

    public init(held: RigHold? = nil, removing: RigRemoval? = nil) {
        (self.held, self.removing) = (held, removing)
        pending = held?.isUnsure == false ? false : nil
    }

    /// Whether to offer "I'm in the rig" beside what is said of the rig.
    public var offersIn: Bool {
        guard let rig else { return false }
        return rig.isChoice ? rig.asks || rig.phase == .left : rig.asks || !isCounted && isOut
    }

    /// The answer to a place names the call the rig is on.
    public mutating func onCall(_ call: SizeUp.ID?) {
        guard follows, rig?.isChoice == true else { return }
        if call != nil, !saysCall {
            // (the first word of it: news only if it isn't the call already known)
            (saysCall, rigCall) = (true, rig?.call)
        }
        guard saysCall, call != rigCall else { return }
        (rigCall, isMoved, askedAt) = (call, true, nil)
    }

    /// The board has been read.
    public mutating func readBoard() { isMoved = false }

    public mutating func saidWithRig(_ unit: String, call: SizeUp.ID) {
        own = (unit, call)
    }

    /// Why their "Responding with the rig" moved no rig: "too_far" or "no_place"; nil: nothing to say.
    public var notMoved: (unit: String, why: String)? {
        // (of a tie, only on the phone that is the rig's: the word is about its place)
        guard let rig, rig.isChoice || rig.isThisPhone == true, !rig.isShared, removing == nil, !isHeld,
              ["too_far", "no_place"].contains(rig.reason) else { return nil }
        return (rig.unit, rig.reason)
    }

    public var isHeld: Bool { held != nil }
    public var isUnsure: Bool { held?.isUnsure == true }

    /// Before an unsent "not in the rig" is told: is it still about what the rig is doing?
    public mutating func weigh(at now: Date) {
        guard pending == false, let held else { return }
        if !held.calls.isEmpty, !calls.isEmpty {
            // (on another call: the person never said it about this one)
            if held.calls.isDisjoint(with: calls) { (self.held, pending) = (nil, nil) }
        } else if !calls.isEmpty || now.timeIntervalSince(held.at) > Self.stale {
            self.held?.isUnsure = true
            pending = nil
        }
    }

    /// The hub wants this phone's places.
    public var isSending: Bool { !isHeld && removing == nil && !isLost && rig?.isShared == true && rig?.isThisPhone == true }
    /// And the phone may read them: only then does it say it is sharing.
    public var isReading: Bool { isSending && location == .granted }

    /// What the hub says of the rig, nil for none. `asOf` is the hub's time of saying it.
    public mutating func heard(_ said: MyRig?, asOf: Date? = nil, at now: Date) {
        if let asOf, let tapAsOf, asOf < tapAsOf { return }     // (read before the hub had the last tap)
        let was = isSending, before = rig
        rig = said
        if said == nil { calls = [] } else if let on = said?.calls { calls = on }
        if said == nil { isOut = false } else if let out = said?.isOut { isOut = out }
        // (it has the word, or there is nothing left to hold back)
        if !isTelling, said?.isShared != true || said?.isThisPhone != true { (held, pending) = (nil, nil) }
        // (no phone is set for the rig, or this one no longer is: there is nothing left to take off)
        if !isTelling, removing != .sharing, said == nil || said?.isThisPhone == nil || removing == .own && said?.isThisPhone == false { removing = nil }
        weigh(at: now)
        (isLost, answeredAt) = (false, now)
        notice(since: before)
        settle(was: was, at: now)
    }

    /// Whether the person shares, as the hub has it.
    public mutating func heard(consent: RigConsent?, asOf: Date? = nil) {
        if let asOf, let tapAsOf, asOf < tapAsOf { return }
        // (a board that says nothing of it says neither yes nor no: what is owed stays owed)
        if removing == .sharing, consent == nil { return }
        self.consent = consent
        if !isTelling, removing == .sharing, consent == .off { removing = nil }
    }

    /// A phone that begins to give the rig's place without its person having said so is told to them.
    private mutating func notice(since before: MyRig?) {
        guard let rig, Self.gives(rig) else {
            // (their word was for the time they were in it)
            if rig?.phase != .inRig || rig?.reason == "standby" { saidIn = false }
            shownAs = nil
            // (asked "Still in it?", the word of where it went stays until they are out)
            if rig?.phase != .left || rig?.isShared != true { along = nil }
            return
        }
        if let along, along.unit != rig.unit || along.call != rig.call { self.along = nil }
        if follows, let before, Self.gives(before), before.unit == rig.unit, let call = rig.call, before.call != nil, before.call != call {
            if own?.call != call { along = RigAlong(unit: rig.unit, call: call) }
            shownAs = nil
        }
        if let before, before.isChoice, before.phase != nil, !Self.gives(before), !saidIn, pending != true, own?.unit != rig.unit {
            shownAs = rig.unit
        }
    }

    /// Whether a phone with this word of its rig is the one giving the rig's place.
    private static func gives(_ rig: MyRig) -> Bool {
        rig.isChoice && rig.isShared && rig.phase == .inRig && !rig.asks && rig.reason != "standby"
    }

    /// The hub's answer to a place.
    public mutating func answered(share: Bool, reason: String, kept: Bool = true, phase: RigPhase? = nil, asks: Bool = false,
                                  at now: Date) {
        guard var rig else { return }
        if isLost && share { return }     // (only a fresh read of the rig starts it again)
        rig.isShared = share
        rig.reason = reason
        // (no more shared and no word of a phase: it is in none)
        if rig.isChoice { rig.phase = share ? phase ?? rig.phase : phase }
        rig.asks = asks
        if share && kept { isCounted = true }
        if reason == "other_phone" { rig.isThisPhone = false }
        if reason == "no_phone" { rig.isThisPhone = nil }
        heard(rig, at: now)
    }

    /// The person's tap: "use this phone" or "I'm in the rig", or "not in the rig". Returns its number.
    @discardableResult
    public mutating func tapped(inRig: Bool, at now: Date) -> Int {
        taps += 1
        (held, pending, isLost) = (inRig ? nil : RigHold(at: now, calls: calls), inRig, false)
        // (a no to sharing stays owed, whatever else is tapped)
        if removing != .sharing { removing = nil }
        (saidIn, shownAs, isCounted) = (false, nil, false)
        (along, own) = (nil, nil)
        answeredAt = now
        (since, latest, sentAt) = (isSending ? now : nil, nil, nil)
        return taps
    }

    /// The person's tap on "stop using this phone" (or the other one), or on not sharing. Returns its number.
    @discardableResult
    public mutating func removed(sharing: Bool = false, at now: Date) -> Int {
        taps += 1
        removing = sharing ? .sharing : rig?.isThisPhone == false ? .other : .own
        (saidIn, shownAs, isCounted) = (false, nil, false)
        (held, pending, isLost) = (nil, nil, false)
        answeredAt = now
        (since, latest, sentAt) = (nil, nil, nil)
        return taps
    }

    /// The hub took the phone off at tap number `tap`; false and nothing changes if the person has tapped since.
    public mutating func confirmedRemoval(tap: Int, _ said: MyRig?, consent: RigConsent? = nil, asOf: Date, at now: Date) -> Bool {
        guard tap == taps else { return false }
        if removing == .sharing { self.consent = consent }
        (removing, isTelling, tapAsOf) = (nil, false, asOf)
        heard(said, at: now)
        return true
    }

    /// The removal couldn't be told. Kept and said again, unless the hub can't do it at all.
    public mutating func unremoved(tap: Int, isPossible: Bool, at now: Date) {
        guard tap == taps else { return }
        isTelling = false
        // (a no to sharing is never given up)
        if !isPossible, removing != .sharing {
            removing = nil
            if isSending { (since, latest, sentAt) = (now, nil, nil) }
        }
    }

    /// The person's yes to sharing has reached the hub.
    public mutating func agreed(_ said: MyRig?, consent: RigConsent?, asOf: Date, at now: Date) {
        if removing == .sharing { removing = nil }
        (self.consent, tapAsOf) = (consent, asOf)
        heard(said, at: now)
    }

    /// The hub's answer to tap number `tap`; false and nothing changes if the person has tapped since.
    public mutating func confirmed(tap: Int, _ said: MyRig?, asOf: Date, at now: Date) -> Bool {
        guard tap == taps else { return false }
        let inRig = pending == true
        (pending, isTelling, tapAsOf) = (nil, false, asOf)
        // (their yes counts only where the answer shows it was taken)
        saidIn = inRig && said?.phase == .inRig
        heard(said, at: now)
        if inRig { (since, latest, sentAt) = (isSending ? now : nil, nil, nil) }
        return true
    }

    /// The tap couldn't be told. "In the rig" is dropped, for the person to try again; "not in the rig" is kept and said again.
    public mutating func unconfirmed(tap: Int) {
        guard tap == taps else { return }
        isTelling = false
        if pending == true { pending = nil }
    }

    /// Stops a share the hub has said nothing about for too long.
    public mutating func expire(at now: Date) {
        guard isSending, let answeredAt, now.timeIntervalSince(answeredAt) >= Self.lost else { return }
        isLost = true
        (since, latest, sentAt, shownAs) = (nil, nil, nil, nil)
    }

    /// Whether to ask the hub for the rig now: nothing has been answered for a while, as when a still rig has nothing new.
    /// In a rig that may be taken to another call, also: at once when an answer to a place names another call, and
    /// now and then with a hub whose answers name none.
    public mutating func shouldAsk(at now: Date) -> Bool {
        if follows, isSending, rig?.isChoice == true {
            if isMoved, askedAt.map({ now.timeIntervalSince($0) >= Self.retry }) ?? true {
                askedAt = now
                return true
            }
            if !saysCall, rig?.phase == .inRig, let from = askedAt ?? since, now.timeIntervalSince(from) >= Self.ask {
                askedAt = now
                return true
            }
        }
        guard isSending, let answeredAt, now.timeIntervalSince(max(answeredAt, askedAt ?? answeredAt)) >= Self.ask else { return false }
        askedAt = now
        return true
    }

    /// A share that ends takes its places with it; one that begins starts from now.
    private mutating func settle(was: Bool, at now: Date) {
        if !isSending { (since, latest, sentAt, isCounted) = (nil, nil, nil, false) }
        else if !was { (since, latest, sentAt) = (now, nil, nil) }
    }

    public mutating func saw(_ fix: RigFix) {
        guard let since, fix.time >= since, (0...Self.worst).contains(fix.accuracy) else { return }
        if fix.time >= latest?.time ?? .distantPast { latest = fix }
    }

    /// The place to send now, with its age at this send; nil when it isn't time or there is none.
    public mutating func due(at now: Date) -> (fix: RigFix, age: TimeInterval)? {
        guard isReading, let latest else { return nil }
        let age = max(0, now.timeIntervalSince(latest.time))
        guard age <= Self.oldest else { return nil }
        if let sentAt, now.timeIntervalSince(sentAt) < (latest.speed > 1 ? Self.moving : Self.stopped) { return nil }
        sentAt = now
        return (latest, age)
    }
}
