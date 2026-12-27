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
    /// Of a choice: the hub asks "Are you in it?".
    public var asks = false
    /// Of a choice: the firehouse they are going to or were at.
    public var place: String? = nil
    /// A crew already out in the rig (#1401): what the hub offers this phone, never seen at the firehouse; nil: nothing,
    /// or a word this version doesn't know.
    public var offer: RigOffer? = nil
    /// Of a choice: the call it was picked for.
    public var pickedFor: SizeUp.ID? = nil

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
    public var offer: RigOffer? = nil

    public init(share: Bool, reason: String, kept: Bool = true, phase: RigPhase? = nil, asks: Bool = false, offer: RigOffer? = nil) {
        (self.share, self.reason, self.kept, self.phase, self.asks, self.offer) = (share, reason, kept, phase, asks, offer)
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

/// "Are you in <rig> now?": asked at once, offered quietly, or neither because the phone is too far away.
public enum RigOffer: String, Sendable {
    case ask, open, tooFar = "too_far"
}

/// "No" to that question, for one rig on one call: kept on the phone only, and never said to the hub.
public struct RigNo: Codable, Equatable, Sendable {
    public let unit: String
    /// The call it was asked for: a pick's own, a tied rig's calls; empty when none was known.
    public let calls: Set<SizeUp.ID>
    public let at: Date

    public init(unit: String, calls: Set<SizeUp.ID>, at: Date) {
        (self.unit, self.calls, self.at) = (unit, calls, at)
    }

    public func covers(_ unit: String, _ calls: Set<SizeUp.ID>) -> Bool {
        // (no call known is its own case: it never stands for one that is)
        self.unit == unit && (self.calls.isEmpty ? calls.isEmpty : !self.calls.isDisjoint(with: calls))
    }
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
    /// Of a tied rig, as the last board had it.
    private var isOut = false
    /// The calls the last board showed the rig on.
    public private(set) var calls: Set<SizeUp.ID> = []
    public private(set) var noes: [RigNo]
    /// Their tap on the quiet offer: the question is put before anything is sent.
    private var opened: RigNo?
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
    /// No call is still the same one after this long.
    static let longest: TimeInterval = 12 * 3600
    /// A rig with no new place to send still asks the hub this often.
    static let ask: TimeInterval = 120
    static let oldest: TimeInterval = 300
    static let worst = 100.0

    public init(held: RigHold? = nil, removing: RigRemoval? = nil, noes: [RigNo] = []) {
        (self.held, self.removing, self.noes) = (held, removing, noes)
        pending = held?.isUnsure == false ? false : nil
    }

    /// Whether to offer "I'm in the rig" beside what is said of the rig.
    public var offersIn: Bool {
        guard let rig, rig.offer == nil else { return false }     // (the hub's offer says it instead)
        return rig.isChoice ? rig.asks || rig.phase == .left : !isCounted && isOut
    }

    /// What to offer of the rig now: nothing unless this phone is reading where it is. After a no, the question is only offered.
    public var offer: RigOffer? {
        guard isReading, let rig, let offer = rig.offer else { return nil }
        return offer == .ask && noes.contains { $0.covers(rig.unit, about) } ? .open : offer
    }

    /// The call a question of the rig is about: a pick's own, else what the board has the unit on, or none.
    public var about: Set<SizeUp.ID> {
        rig?.isChoice == true ? Set([rig?.pickedFor].compactMap { $0 }) : calls
    }

    /// Whether the question is on the screen: the hub's asking, or their own tap on the quiet offer.
    public var isAsking: Bool {
        guard let rig, let offer else { return false }
        return offer == .ask || offer == .open && opened?.covers(rig.unit, about) == true
    }

    public func question(at now: Date) -> RigNo? {
        rig.map { RigNo(unit: $0.unit, calls: about, at: now) }
    }

    /// Where "Not in the rig" is beside what is said of the rig: everywhere but a pick still on its way.
    public var offersOut: Bool {
        guard let rig else { return false }
        return !(rig.isChoice && rig.phase == .onWay)
    }

    public mutating func askMyself(at now: Date) {
        if let rig, offer == .open { opened = RigNo(unit: rig.unit, calls: about, at: now) }
    }

    public mutating func saidNo(_ no: RigNo) {
        opened = nil
        noes = (noes.filter { $0 != no } + [no]).suffix(8)
    }

    /// The person's yes, about to be sent: what was asked before it is not taken any more. Returns its number.
    public mutating func saidYes() -> Int {
        taps += 1
        let about = about
        if let rig { noes.removeAll { $0.covers(rig.unit, about) } }
        return taps
    }

    /// The hub's answer to that yes.
    public mutating func taken(tap: Int, _ said: MyRig?, asOf: Date, at now: Date) {
        guard tap == taps else { return }
        tapAsOf = asOf
        saidIn = said?.phase == .inRig
        heard(said, at: now)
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
        // (no longer on offer: a tap on it is forgotten)
        if rig?.offer != .ask, rig?.offer != .open { opened = nil }
        noes.removeAll { now.timeIntervalSince($0.at) > ($0.calls.isEmpty ? Self.stale : Self.longest) }
        // (a no said with no call known is over once one is)
        let about = about
        if let unit = rig?.unit, !about.isEmpty { noes.removeAll { $0.unit == unit && $0.calls.isEmpty } }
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
            return
        }
        if let before, before.isChoice, before.phase != nil, !Self.gives(before), !saidIn, pending != true { shownAs = rig.unit }
    }

    /// Whether a phone with this word of its rig is the one giving the rig's place.
    private static func gives(_ rig: MyRig) -> Bool {
        rig.isChoice && rig.isShared && rig.phase == .inRig && !rig.asks && rig.reason != "standby"
    }

    /// The hub's answer to a place.
    public mutating func answered(share: Bool, reason: String, kept: Bool = true, phase: RigPhase? = nil, asks: Bool = false,
                                  offer: RigOffer? = nil, at now: Date) {
        guard var rig else { return }
        if isLost && share { return }     // (only a fresh read of the rig starts it again)
        rig.isShared = share
        rig.reason = reason
        rig.offer = share ? offer : nil
        // (no more shared and no word of a phase: it is in none)
        if rig.isChoice { (rig.phase, rig.asks) = (share ? phase ?? rig.phase : phase, asks) }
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
    public mutating func shouldAsk(at now: Date) -> Bool {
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
