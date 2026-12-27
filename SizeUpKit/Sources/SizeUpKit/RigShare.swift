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

    public init(unit: String, isShared: Bool, isThisPhone: Bool?, reason: String) {
        (self.unit, self.isShared, self.isThisPhone, self.reason) = (unit, isShared, isThisPhone, reason)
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

/// "Stop using this phone", until the hub has it: kept across launches.
public enum RigRemoval: String, Sendable {
    /// This phone was the rig's, or it was the person's other one that they took off.
    case own, other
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
    static let oldest: TimeInterval = 300
    static let worst = 100.0

    public init(held: RigHold? = nil, removing: RigRemoval? = nil) {
        (self.held, self.removing) = (held, removing)
        pending = held?.isUnsure == false ? false : nil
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
        let was = isSending
        rig = said
        if said == nil { calls = [] } else if let on = said?.calls { calls = on }
        // (it has the word, or there is nothing left to hold back)
        if !isTelling, said?.isShared != true || said?.isThisPhone != true { (held, pending) = (nil, nil) }
        // (no phone is set for the rig, or this one no longer is: there is nothing left to take off)
        if !isTelling, said == nil || said?.isThisPhone == nil || removing == .own && said?.isThisPhone == false { removing = nil }
        weigh(at: now)
        (isLost, answeredAt) = (false, now)
        settle(was: was, at: now)
    }

    /// The hub's answer to a place.
    public mutating func answered(share: Bool, reason: String, at now: Date) {
        guard var rig else { return }
        if isLost && share { return }     // (only a fresh read of the rig starts it again)
        rig.isShared = share
        rig.reason = reason
        if reason == "other_phone" { rig.isThisPhone = false }
        if reason == "no_phone" { rig.isThisPhone = nil }
        heard(rig, at: now)
    }

    /// The person's tap: "use this phone" or "I'm in the rig", or "not in the rig". Returns its number.
    @discardableResult
    public mutating func tapped(inRig: Bool, at now: Date) -> Int {
        taps += 1
        (held, pending, isLost, removing) = (inRig ? nil : RigHold(at: now, calls: calls), inRig, false, nil)
        answeredAt = now
        (since, latest, sentAt) = (isSending ? now : nil, nil, nil)
        return taps
    }

    /// The person's tap on "stop using this phone" (or the other one). Returns its number.
    @discardableResult
    public mutating func removed(at now: Date) -> Int {
        taps += 1
        removing = rig?.isThisPhone == false ? .other : .own
        (held, pending, isLost) = (nil, nil, false)
        answeredAt = now
        (since, latest, sentAt) = (nil, nil, nil)
        return taps
    }

    /// The hub took the phone off at tap number `tap`; false and nothing changes if the person has tapped since.
    public mutating func confirmedRemoval(tap: Int, _ said: MyRig?, asOf: Date, at now: Date) -> Bool {
        guard tap == taps else { return false }
        (removing, isTelling, tapAsOf) = (nil, false, asOf)
        heard(said, at: now)
        return true
    }

    /// The removal couldn't be told. Kept and said again, unless the hub can't do it at all.
    public mutating func unremoved(tap: Int, isPossible: Bool, at now: Date) {
        guard tap == taps else { return }
        isTelling = false
        if !isPossible {
            removing = nil
            if isSending { (since, latest, sentAt) = (now, nil, nil) }
        }
    }

    /// The hub's answer to tap number `tap`; false and nothing changes if the person has tapped since.
    public mutating func confirmed(tap: Int, _ said: MyRig?, asOf: Date, at now: Date) -> Bool {
        guard tap == taps else { return false }
        let inRig = pending == true
        (pending, isTelling, tapAsOf) = (nil, false, asOf)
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
        (since, latest, sentAt) = (nil, nil, nil)
    }

    /// Whether to ask the hub for the rig now: nothing has been answered for a while, as when a still rig has nothing new.
    public mutating func shouldAsk(at now: Date) -> Bool {
        guard isSending, let answeredAt, now.timeIntervalSince(max(answeredAt, askedAt ?? answeredAt)) >= Self.ask else { return false }
        askedAt = now
        return true
    }

    /// A share that ends takes its places with it; one that begins starts from now.
    private mutating func settle(was: Bool, at now: Date) {
        if !isSending { (since, latest, sentAt) = (nil, nil, nil) }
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
