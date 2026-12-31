import Foundation

/// The person's own rig, as the hub has it (the snapshot's `my_rig`); there is none for a person tied to no rig.
public struct MyRig: Equatable, Sendable {
    public let unit: String
    /// The hub's id of that unit, as its answers to the places name it.
    public var unitID: String? = nil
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
    /// The hub has their yes, and it counts once the rig is responding (#1482). A choice's phase may say "in the rig" already.
    public var isYesKept = false
    /// Of a choice: the firehouse they are going to or were at.
    public var place: String? = nil
    /// Of a choice: the call it was picked for.
    public var call: SizeUp.ID? = nil
    /// Of a tie: the person's yes or no is about being shown in their own car alone. A no stops nothing of the rig's.
    public var isSharingOwnCar = false
    /// Of a tie: they are shown in their own car, on the way or at the firehouse.
    public var ownCar: RigPhase? = nil
    /// The rig they picked has left without them (#1503): they are in their own car.
    public var isLeftBehind = false

    public init(unit: String, isShared: Bool, isThisPhone: Bool?, reason: String) {
        (self.unit, self.isShared, self.isThisPhone, self.reason) = (unit, isShared, isThisPhone, reason)
    }
}

/// What the hub says of a place sent to it. `kept` false with `share` true: not taken, go on.
public struct RigReply: Sendable {
    /// The unit it is about, and the hub's time of saying it; nil: not said.
    public var unitID: String? = nil
    public var asOf: Date? = nil
    public let share: Bool
    public let reason: String
    public var kept = true
    public var phase: RigPhase? = nil
    /// As MyRig's.
    public var ownCar: RigPhase? = nil
    public var asks = false
    public var isYesKept = false
    /// The call the rig is on now; nil: none, or a hub that doesn't say.
    public var rigCall: SizeUp.ID? = nil

    public init(share: Bool, reason: String, kept: Bool = true, phase: RigPhase? = nil, asks: Bool = false, isYesKept: Bool = false, rigCall: SizeUp.ID? = nil) {
        (self.share, self.reason, self.kept, self.phase, self.asks, self.isYesKept, self.rigCall) = (share, reason, kept, phase, asks, isYesKept, rigCall)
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

    /// Near enough over the few hundred metres it is asked about.
    func metres(from other: RigFix) -> Double {
        let north = (latitude - other.latitude) * 111_200
        let east = (longitude - other.longitude) * 111_200 * cos(latitude * .pi / 180)
        return (north * north + east * east).squareRoot()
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

/// The hub's question whether the person is in the rig (#1482).
public struct InRigAsk: Equatable, Sendable {
    public let unit: String
    /// This phone has stood for the rig: "Still in it?".
    public let isStill: Bool
}

/// Whether this phone shares its location while its person responds to a rig they picked; nil where they aren't asked.
public enum RigConsent: String, Sendable { case unasked, on, off }

/// What the hub asks of the yes (the snapshot's `sharing_wording`): the wording it asks for, and the one this phone's
/// standing answer was given to (0: no answer).
public struct SharingWording: Equatable, Sendable {
    public let asks, has: Int
    /// The newest wording this app has the words of.
    public static let known = 2

    public init(asks: Int, has: Int) { (self.asks, self.has) = (asks, has) }
}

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
    /// Nil: the hub asks nothing new, or has had the answer.
    public private(set) var wording: SharingWording?
    /// The hub has asked in the new words: they are what is said, and what a yes or no is said to. Kept across launches.
    public var knowsNewWords = false
    /// The version sent with a yes or no; nil: none, as to a hub that hasn't spoken of wordings.
    public var version: Int? { knowsNewWords ? SharingWording.known : nil }
    /// Whether the new words are to be put to this person: nobody who turned sharing off is asked again. With no answer
    /// yet they have said neither; an answer that isn't a yes is a no.
    public var isNewWordingDue: Bool {
        guard let wording, removing != .sharing, wording.has < min(wording.asks, SharingWording.known) else { return false }
        return wording.has == 0 ? consent != .off : consent == .on
    }
    /// Their yes is to the old words: what is new is said of it, and they may keep it as it was.
    public var isYesToOldWords: Bool { isNewWordingDue && consent == .on }
    /// Their yes covers the new words, so routes are kept of it (false where nothing says so).
    public var isYesToNewWords: Bool { consent == .on && knowsNewWords && wording == nil && removing != .sharing }
    /// Whether "Responding with the rig" may bring iOS's question about location: only for somebody the hub asks about
    /// sharing, or has the yes of. Anybody else just has the answer sent.
    public var asksLocationWithRig: Bool { removing != .sharing && (consent == .unasked || consent == .on) }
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
    /// The answer being taken said that this tied phone doesn't count for the rig yet.
    private var isRefused = false
    private var answeredAt: Date?, askedAt: Date?
    /// No place taken before this is sent: when the share was first seen, or the person's last tap.
    private var since: Date?
    private var latest: RigFix?
    private var sentAt: Date?

    /// The hub tells whose phone is the rig by the signs (`rig_signs`, #1482). False, also where it hasn't said:
    /// nothing below is done.
    public var signs = false {
        didSet { if !signs { (proof, proofSent, proved, wasIn, wasOut, saysPhase, saidAsOf) = (nil, nil, nil, false, false, false, nil) } }
    }
    /// The phone's last known place from before this share, still to be sent.
    private var proof: RigFix?
    private var proofAt: Date?
    /// It is on its way: only that one is kept to be sent again.
    private var proofSent: RigFix?
    /// What it would be, while the hub hasn't said whether it goes by the signs.
    private var known: RigFix?
    /// The share that has had its last known place: one for each, across launches too.
    public private(set) var proved: String?
    /// When the person last said yes or no to sharing, or to being in the rig: nothing from before it is sent.
    public private(set) var wordAt: Date?
    /// Since this share began the phone has stood for the rig, and: it has been known not to.
    private var wasIn = false, wasOut = false
    /// The hub has given a phase in this share: from then on one left out isn't made up for by the places it took.
    private var saysPhase = false
    /// The last answer to a place took the word of a tied rig away for want of a phase: `rig_signs` may be off now.
    public private(set) var doubtsSigns = false
    /// The hub's time of the last word taken: a board and an answer to a place may cross.
    private var saidAsOf: Date?
    /// How many words of the hub have been taken, and how many when it had the last tap.
    private var words = 0, tapWords = 0
    /// Something was left out that only the board can clear up: the count of words then.
    private var wanted: Int?

    /// What was known when something was asked of the hub.
    public struct Moment: Sendable {
        fileprivate let signIn: UUID
        fileprivate let words: Int
        fileprivate let unit, unitID: String?
    }
    /// Signing out makes a new share: what was asked under the one before is told apart by this.
    private let signIn = UUID()
    public var moment: Moment { Moment(signIn: signIn, words: words, unit: rig?.unit, unitID: rig?.unitID) }

    /// Whether an answer is older than one already taken. The hub's times say so only of two that were under way
    /// together: its clock may be set back, and what was asked after the last answer came is always newer.
    private func isOver(_ asOf: Date?, sent: Moment?) -> Bool {
        if isBeforeTap(asOf, sent: sent) { return true }
        guard signs, let asOf, let saidAsOf, sent.map({ $0.words < words }) ?? true else { return false }
        return asOf < saidAsOf
    }

    private func isBeforeTap(_ asOf: Date?, sent: Moment?) -> Bool {
        guard let asOf, let tapAsOf, sent.map({ $0.words < tapWords }) ?? true else { return false }
        return asOf < tapAsOf
    }

    /// The board is to be read now.
    public mutating func wantBoard() { (wanted, askedAt) = (words, nil) }
    public var wantsBoard: Bool { wanted != nil }
    /// Where the place sent last was.
    private var sentFrom: RigFix?

    static let moving: TimeInterval = 5, stopped: TimeInterval = 30
    /// This far from the last place sent it is moving, whatever iOS says of its speed.
    static let moved = 50.0
    /// The last known place is sent only if it is this good.
    static let good = 50.0
    /// Without an answer for this long, reading stops.
    static let lost: TimeInterval = 600
    /// An unsent "not in the rig" whose call can't be told is good for this long.
    static let stale: TimeInterval = 3600
    /// A rig with no new place to send still asks the hub this often.
    static let ask: TimeInterval = 120
    static let retry: TimeInterval = 10
    static let oldest: TimeInterval = 300
    static let worst = 100.0

    public init(held: RigHold? = nil, removing: RigRemoval? = nil, proved: String? = nil, wordAt: Date? = nil) {
        (self.held, self.removing, self.proved, self.wordAt) = (held, removing, proved, wordAt)
        pending = held?.isUnsure == false ? false : nil
    }

    /// Whether to offer "I'm in the rig" beside what is said of the rig.
    public var offersIn: Bool {
        guard let rig else { return false }
        if signs { return rig.asks || !isYesWaiting && (rig.phase == .left || !rig.isChoice && rig.phase == nil && !isCounted && isOut) }
        return rig.isChoice ? rig.asks || rig.phase == .left : rig.asks || !isCounted && isOut
    }

    /// They said yes, and it counts once the rig is responding.
    public var isYesWaiting: Bool { signs && rig?.isYesKept == true }

    /// What the hub asks now, for a notification of the app's own.
    public var question: InRigAsk? {
        // (answered: it goes, and comes back if the hub didn't get that or asks still)
        guard signs, isSending, pending != true, let rig, rig.asks else { return nil }
        return InRigAsk(unit: rig.unit, isStill: wasIn)
    }

    /// Whether this phone stands for the rig now, as far as the hub has said.
    public var isRig: Bool { rig.map(gives) ?? false }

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
        guard let rig, rig.isChoice || rig.isThisPhone == true, !rig.isShared, !stopsRig, !isHeld,
              ["too_far", "no_place"].contains(rig.reason) else { return nil }
        return (rig.unit, rig.reason)
    }

    public var isHeld: Bool { held != nil }
    /// Whether the list of calls may ask about being in the rig: only while there is a call it can be about. The hub
    /// keeps "not in the rig" until the rig's next call, long after the last one closed. `isBoardFresh`: what is on
    /// the list is the hub's word of just now; a "Not in the rig" still on its way stands without that.
    public func mayAskOfTheRig(isBoardFresh: Bool) -> Bool { !calls.isEmpty && (isBoardFresh || isHeld) }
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

    /// A phone taken off, or a no to sharing, that stops this phone's places until the hub has it. A tied person's no
    /// about their own car never does: the rig's sharing goes on.
    public var stopsRig: Bool { removing != nil && !(removing == .sharing && rig?.isSharingOwnCar == true) }

    /// A tied person shown in their own car; gone at once on their no.
    public var shownInOwnCar: RigPhase? {
        guard removing != .sharing, consent != .off, let rig, rig.isShared, rig.isThisPhone == true, !rig.asks, !isRig else { return nil }
        return rig.ownCar
    }

    /// The hub wants this phone's places.
    public var isSending: Bool { !isHeld && !stopsRig && !isLost && rig?.isShared == true && rig?.isThisPhone == true }
    /// And the phone may read them: only then does it say it is sharing.
    public var isReading: Bool { isSending && location == .granted }

    /// What the board says of the rig, nil for none. `asOf` is the hub's time of saying it, `sent` when it was asked.
    /// False: older than what is known, and not taken.
    @discardableResult
    public mutating func heard(_ said: MyRig?, asOf: Date? = nil, sent: Moment? = nil, at now: Date) -> Bool {
        if isOver(asOf, sent: sent) {
            if isSending, said?.isShared != true || said?.isThisPhone != true { wantBoard() }
            return false
        }
        if let wanted, sent.map({ $0.words >= wanted }) ?? true { self.wanted = nil }
        var said = said
        // (of a tie, a phase left out of the board says nothing against the one before)
        if signs, saysPhase, isSending, let rig, !rig.isChoice, !rig.asks, said?.unit == rig.unit, said?.isChoice == false,
           said?.isShared == true, said?.isThisPhone == true, said?.asks == false, said?.phase == nil { said?.phase = rig.phase }
        take(said, asOf: asOf, at: now)
        return true
    }

    private mutating func take(_ said: MyRig?, asOf: Date?, at now: Date) {
        words += 1
        if let asOf { saidAsOf = asOf }
        let was = isSending, before = rig
        if before?.unit != said?.unit {
            (wasIn, wasOut, saysPhase) = (false, false, false)
            if signs { isCounted = false }
        }
        rig = said
        if signs, let said {
            if said.phase != nil { saysPhase = true }
            if said.asks || said.phase != nil && said.phase != .inRig { isCounted = false }
        }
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

    /// The person's own answer to a call came back with the rig they are getting: sharing starts at once, not at the
    /// next read of the board (#1482). A board read before that answer is not taken after it.
    public mutating func heard(withAnswer said: MyRig, asOf: Date, sent: Moment? = nil, at now: Date) {
        guard signs, said.isShared, said.isThisPhone == true, !said.isChoice || consent == .on, !isTelling,
              removing == nil || removing == .sharing && said.isSharingOwnCar else { return }
        // (sent under an earlier sign-in: the rig is another person's)
        if let sent, sent.signIn != signIn { return }
        if isOver(asOf, sent: sent) { return }
        takeAfterTap(said, asOf: asOf, at: now)
    }

    /// The answer to what the person said: anything asked before it and older is not taken after it.
    private mutating func takeAfterTap(_ said: MyRig?, asOf: Date, at now: Date) {
        tapAsOf = asOf
        take(said, asOf: asOf, at: now)
        tapWords = words
    }

    /// Whether the person shares, as the hub has it.
    public mutating func heard(consent: RigConsent?, wording: SharingWording? = nil, asOf: Date? = nil, sent: Moment? = nil) {
        if isBeforeTap(asOf, sent: sent) { return }
        self.wording = wording
        if wording != nil { knowsNewWords = true }
        // (a board that says nothing of it says neither yes nor no: what is owed stays owed)
        if removing == .sharing, consent == nil { return }
        self.consent = consent
        if !isTelling, removing == .sharing, consent == .off { removing = nil }
    }

    /// A phone that begins to give the rig's place without its person having said so is told to them.
    private mutating func notice(since before: MyRig?) {
        guard let rig, gives(rig) else {
            // (nothing is announced of a tied phone that may have been the rig all along)
            if let rig, signs, !rig.isChoice, rig.isShared, !rig.asks, rig.phase != nil || isRefused { wasOut = true }
            // (their word was for the time they were in it)
            if rig?.phase != .inRig || rig?.reason == "standby" { saidIn = false }
            shownAs = nil
            // (asked "Still in it?", the word of where it went stays until they are out)
            if rig?.phase != .left || rig?.isShared != true { along = nil }
            return
        }
        defer { (wasIn, wasOut) = (true, false) }
        guard rig.isChoice else {
            if wasOut, !saidIn, pending != true, own?.unit != rig.unit { shownAs = rig.unit }
            return
        }
        if let along, along.unit != rig.unit || along.call != rig.call { self.along = nil }
        if follows, let before, gives(before), before.unit == rig.unit, let call = rig.call, before.call != nil, before.call != call {
            if own?.call != call { along = RigAlong(unit: rig.unit, call: call) }
            shownAs = nil
        }
        if let before, before.isChoice, before.phase != nil, !gives(before), !saidIn, pending != true, own?.unit != rig.unit {
            shownAs = rig.unit
        }
    }

    /// Whether a phone with this word of its rig is the one giving the rig's place.
    private func gives(_ rig: MyRig) -> Bool {
        guard rig.isShared, !rig.asks, rig.reason != "standby", !(signs && rig.isYesKept) else { return false }
        if rig.isChoice { return rig.phase == .inRig }
        // (of a tie only a hub that goes by the signs says a phase, and not every one)
        return signs && rig.isThisPhone == true && (rig.phase == .inRig || rig.phase == nil && isCounted)
    }

    /// The hub's answer to a place. False: it isn't about this rig, or older than what is known.
    /// A stop is left out only if it is surely over: about the rig they had when it was sent and have no more, or older.
    @discardableResult
    public mutating func answered(share: Bool, reason: String, kept: Bool = true, phase: RigPhase? = nil, asks: Bool = false,
                                  isYesKept: Bool = false, unitID: String? = nil, ownCar: RigPhase? = nil, asOf: Date? = nil,
                                  sent: Moment? = nil, at now: Date) -> Bool {
        doubtsSigns = false
        guard var rig else { return false }
        if signs, isOver(asOf, sent: sent) {
            if !share { wantBoard() }
            return false
        }
        if let unitID, let mine = rig.unitID, unitID != mine {
            let isOfOneBefore = sent.map { $0.unit != rig.unit && $0.unitID == unitID } ?? false
            if !share, !isOfOneBefore {
                // (they have another rig, or none: which one the board says)
                (rig.isShared, rig.reason, rig.phase, rig.asks, rig.isYesKept) = (false, "", nil, false, false)
                take(rig, asOf: asOf, at: now)
            }
            wantBoard()
            return false
        }
        if isLost && share { return true }     // (only a fresh read of the rig starts it again)
        let wasRig = isRig
        rig.isShared = share
        rig.reason = reason
        // (no more shared and no word of a phase: it is in none)
        if rig.isChoice { rig.phase = share ? phase ?? rig.phase : phase }
        // (of a tie, left out means that the hub can't tell now)
        else if signs { rig.phase = phase }
        (rig.asks, rig.isYesKept) = (asks, isYesKept)
        // (every answer to a place says it while it is so)
        rig.ownCar = share ? ownCar : nil
        // (it is over; a yes to the old wording is never shown, and hears so from the board)
        if !share, rig.isLeftBehind { (rig.isLeftBehind, wanted, askedAt) = (false, words, nil) }
        if share && kept { isCounted = true }
        // (a hub that did say a phase and doesn't now: it goes by this place)
        if signs, share, !kept, phase == nil, saysPhase { isCounted = false }
        isRefused = share && !kept && !isCounted
        defer { isRefused = false }
        if reason == "other_phone" { rig.isThisPhone = false }
        if reason == "no_phone" { rig.isThisPhone = nil }
        take(rig, asOf: asOf, at: now)
        doubtsSigns = signs && !rig.isChoice && share && !kept && phase == nil && wasRig && !isRig
        return true
    }

    /// Their word, a yes or a no: no place from before it is sent.
    private mutating func said(at now: Date) {
        (wordAt, proof, proofSent, known) = (now, nil, nil, nil)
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
        said(at: now)
        if !inRig { wasIn = false }
        answeredAt = now
        (since, latest, sentAt) = (isSending ? now : nil, nil, nil)
        return taps
    }

    /// The person's tap on "stop using this phone" (or the other one), or on not sharing. Returns its number.
    @discardableResult
    public mutating func removed(sharing: Bool = false, at now: Date) -> Int {
        taps += 1
        // (a tied person's no about their own car: the rig's places, and their word about the rig, stay as they are)
        if sharing, rig?.isSharingOwnCar == true {
            removing = .sharing
            rig?.ownCar = nil
            return taps
        }
        removing = sharing ? .sharing : rig?.isThisPhone == false ? .other : .own
        (saidIn, shownAs, isCounted) = (false, nil, false)
        (held, pending, isLost) = (nil, nil, false)
        wasIn = false
        said(at: now)
        answeredAt = now
        (since, latest, sentAt) = (nil, nil, nil)
        return taps
    }

    /// The hub took the phone off at tap number `tap`; false and nothing changes if the person has tapped since.
    public mutating func confirmedRemoval(tap: Int, _ said: MyRig?, consent: RigConsent? = nil, asOf: Date, at now: Date) -> Bool {
        guard tap == taps else { return false }
        if removing == .sharing { (self.consent, wording) = (consent, nil) }
        (removing, isTelling) = (nil, false)
        takeAfterTap(said, asOf: asOf, at: now)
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
        (self.consent, wording) = (consent, nil)
        self.said(at: now)
        takeAfterTap(said, asOf: asOf, at: now)
    }

    /// The hub's answer to tap number `tap`; false and nothing changes if the person has tapped since.
    public mutating func confirmed(tap: Int, _ said: MyRig?, asOf: Date, at now: Date) -> Bool {
        guard tap == taps else { return false }
        let inRig = pending == true
        (pending, isTelling) = (nil, false)
        // (their yes counts only where the answer shows it was taken)
        saidIn = inRig && said?.phase == .inRig && !(signs && said?.isYesKept == true)
        takeAfterTap(said, asOf: asOf, at: now)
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
        if wantsBoard, askedAt.map({ now.timeIntervalSince($0) >= Self.retry }) ?? true {
            askedAt = now
            return true
        }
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
        if !isSending {
            (since, latest, sentAt, isCounted) = (nil, nil, nil, false)
            (proof, proofSent, known, proved) = (nil, nil, nil, nil)
            (wasIn, wasOut, saysPhase) = (false, false, false)
        } else if !was || since == nil {
            // (nil in a share that goes on: they said no and then yes, and the hub had only the yes)
            (since, latest, sentAt) = (now, nil, nil)
        } else if proved != nil {
            proved = name          // (the same share, taken along to another call)
        }
    }

    /// Which share this is.
    private var name: String { "\(rig?.unit ?? "")|\(rig?.call ?? "")" }

    /// Whether the phone's last known place is wanted: once for a share, as it starts to read.
    public var wantsLastKnown: Bool {
        signs && isReading && proof == nil && proved != name && (rig?.isChoice != true || consent == .on)
    }

    /// Where the phone was before this share, as iOS last knew it: it may show the hub that the person was already at the
    /// firehouse. Sent with its true age, and never one from before their last yes or no.
    public mutating func lastKnown(_ fix: RigFix, at now: Date) {
        // (a hub that may still say that it goes by the signs)
        if !signs, isReading { known = fix }
        guard wantsLastKnown, let since, fix.time < since, (0...Self.oldest).contains(now.timeIntervalSince(fix.time)),
              (0...Self.good).contains(fix.accuracy), !isBeforeWord(fix) else { return }
        (proof, proofAt, proved) = (fix, nil, name)
    }

    /// The hub has said that it goes by the signs, with the share under way.
    public mutating func goBySigns(at now: Date) {
        signs = true
        if let known { lastKnown(known, at: now) }
        known = nil
    }

    private func isBeforeWord(_ fix: RigFix) -> Bool { wordAt.map { fix.time < $0 } ?? false }

    /// A place that didn't get there. Only the last known one is sent again: of the others the next one goes.
    public mutating func unsent(_ fix: RigFix, at now: Date) {
        guard signs, fix == proofSent else { return }
        proofSent = nil
        if isSending, !isBeforeWord(fix) { (proof, proofAt) = (fix, now) }
    }

    public mutating func saw(_ fix: RigFix) {
        guard let since, fix.time >= since, (0...Self.worst).contains(fix.accuracy) else { return }
        if fix.time >= latest?.time ?? .distantPast { latest = fix }
    }

    /// The place to send now, with its age at this send; nil when it isn't time or there is none.
    public mutating func due(at now: Date) -> (fix: RigFix, age: TimeInterval)? {
        guard isReading else { return nil }
        if let first = proof {
            let age = now.timeIntervalSince(first.time)
            if !(0...Self.oldest).contains(age) || isBeforeWord(first) { proof = nil } else if proofAt.map({ now.timeIntervalSince($0) >= Self.moving }) ?? true {
                (proof, proofSent) = (nil, first)
                return (first, age)
            }
        }
        guard let latest, !(signs && isBeforeWord(latest)) else { return nil }
        let age = max(0, now.timeIntervalSince(latest.time))
        guard age <= Self.oldest else { return nil }
        if let sentAt, now.timeIntervalSince(sentAt) < (isMoving(latest) ? Self.moving : Self.stopped) { return nil }
        (sentAt, sentFrom) = (now, latest)
        return (latest, age)
    }

    /// iOS may give no speed as a rig pulls out: then it is how far it is from the last place sent.
    private func isMoving(_ fix: RigFix) -> Bool {
        if fix.speed > 1 { return true }
        guard signs, let sentFrom else { return false }
        return fix.metres(from: sentFrom) >= Self.moved
    }
}
