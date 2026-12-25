import Foundation

/// The person's own rig, as the hub has it (the snapshot's `my_rig`); there is none for a person tied to no rig.
public struct MyRig: Equatable, Sendable {
    public let unit: String
    /// The hub wants places now: the rig is on a call or on its way back.
    public var isShared: Bool
    /// Nil: no phone is set for the rig. False: another one is.
    public var isThisPhone: Bool?
    public var reason: String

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

/// Which place may be sent, and when. Nothing is read or sent except while `isSending`.
public struct RigShare: Sendable {
    public private(set) var rig: MyRig?
    /// The person said they aren't in the rig and the hub hasn't confirmed it: nothing is sent whatever it says.
    public private(set) var isHeld: Bool
    /// No place taken before this is sent: when the share was first seen, or the person's last tap.
    private var since: Date?
    private var latest: RigFix?
    private var sentAt: Date?

    static let moving: TimeInterval = 5, stopped: TimeInterval = 30
    static let oldest: TimeInterval = 300
    static let worst = 100.0

    public init(isHeld: Bool = false) { self.isHeld = isHeld }

    public var isSending: Bool { !isHeld && rig?.isShared == true && rig?.isThisPhone == true }

    /// What the hub says of the rig; nil for none.
    public mutating func heard(_ said: MyRig?, at now: Date) {
        let was = isSending
        rig = said
        // (it has the word, or there is nothing left to hold back)
        if said?.isShared != true || said?.isThisPhone != true { isHeld = false }
        settle(was: was, at: now)
    }

    /// The hub's answer to a place.
    public mutating func answered(share: Bool, reason: String, at now: Date) {
        guard var rig else { return }
        rig.isShared = share
        rig.reason = reason
        if reason == "other_phone" { rig.isThisPhone = false }
        if reason == "no_phone" { rig.isThisPhone = nil }
        heard(rig, at: now)
    }

    /// The person's tap: "use this phone" or "I'm in the rig", or "not in the rig".
    public mutating func tapped(inRig: Bool, at now: Date) {
        isHeld = !inRig
        (since, latest, sentAt) = (isSending ? now : nil, nil, nil)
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
        guard isSending, let latest else { return nil }
        let age = max(0, now.timeIntervalSince(latest.time))
        guard age <= Self.oldest else { return nil }
        if let sentAt, now.timeIntervalSince(sentAt) < (latest.speed > 1 ? Self.moving : Self.stopped) { return nil }
        sentAt = now
        return (latest, age)
    }
}
