import Foundation

/// What a person says of themselves on this phone. The only thing the app ever changes on the hub.
public enum Statement: Codable, Hashable, Sendable {
    public enum Answer: String, Codable, Sendable { case toStation, toScene, arrived, notComing }

    /// The firehouse and the rig a driver or an officer is going for: ids, nil for not said.
    public struct Getting: Codable, Hashable, Sendable {
        public let place, rig: String?
        public init(place: String?, rig: String? = nil) { (self.place, self.rig) = (place, rig) }
    }

    case answer(Answer, call: String, getting: Getting? = nil)
    /// `until` by the hub's clock. `place`: a firehouse's id, "" for none of them, nil when the hub doesn't ask.
    case duty(isOn: Bool, until: Date?, place: String? = nil)
    /// Takes back an answer an automation sent. Not "not coming": as before anything was said.
    case withdraw(call: String)

    /// What it is about: only the newest on each counts.
    /// A notice has been seen: never an answer, and never takes one's place.
    case acknowledge(call: String)

    public enum Subject: Codable, Hashable, Sendable {
        case call(String), duty, notice(String)

        var isNotice: Bool { if case .notice = self { true } else { false } }
    }

    public var subject: Subject {
        switch self {
        case .answer(_, let call, _), .withdraw(let call): .call(call)
        case .duty: .duty
        case .acknowledge(let call): .notice(call)
        }
    }
}

/// When something was tapped, by a clock that runs while the phone sleeps and that setting the time doesn't move.
public struct Tap: Codable, Hashable, Sendable {
    let boot: String
    let clock: TimeInterval
    /// For the age across a restart, when the other clock starts over.
    let wall: Date

    public init(boot: String, clock: TimeInterval, wall: Date) { (self.boot, self.clock, self.wall) = (boot, clock, wall) }

    public static var now: Tap {
        var size = 0
        sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0)
        var bytes = [UInt8](repeating: 0, count: size)
        sysctlbyname("kern.bootsessionuuid", &bytes, &size, nil, 0)
        return Tap(boot: String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self), clock: TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9, wall: .now)
    }

    public func age(at now: Tap) -> TimeInterval { max(0, boot == now.boot ? now.clock - clock : now.wall.timeIntervalSince(wall)) }
}

/// What was said on this phone and what the hub made of it. Nothing said is lost, and nothing counts as said until the hub has it.
public struct Outbox: Codable, Equatable, Sendable {
    public struct Change: Codable, Hashable, Sendable {
        public let statement: Statement
        /// This phone's count of what was said on it: the hub puts it in order by this, and knows a repeat.
        public internal(set) var count: Int
        public let tap: Tap
        /// Sent anew under a new count, or after the hub lost it. Once is enough.
        var isAgain = false
        /// Tapped on an alert, and not yet compared with what the hub has: a "To station" that is there already isn't sent
        /// again, or the rig picked for it would be lost. Optional: what an older app kept doesn't say.
        var isUncompared: Bool?
        /// Sent by an automation, not the person's hand. Optional for the same reason.
        public internal(set) var isAuto: Bool?

        /// The hub's "no" to these is the end of it: nothing is said again over what stands.
        var isFinalWhenRefused: Bool { if case .withdraw = statement { true } else { isAuto == true } }
    }

    /// The hub has it, as of its own time.
    private struct Taken: Codable, Equatable, Sendable {
        let change: Change
        let at: Date
    }

    /// Longer ago than this, the hub doesn't take it.
    static let limit: TimeInterval = 24 * 3600

    public private(set) var count = 0
    private var waiting: [Change] = []
    private var taken: [Taken] = []
    /// Never got to the hub, or wasn't taken there. Until the person has seen it.
    public private(set) var lost: Set<Statement.Subject> = []
    /// The newest count for which the phone was asked to wake the app. Optional: what an older app kept doesn't say.
    private var watched: Int?
    /// Who the person is, as others see them: kept across runs, so that what they acknowledged is told apart without a
    /// signal. Forgotten at sign-out. Optional here and below: what an older app kept doesn't say.
    var person: String?
    /// Of the lost, the notices that were closed before the acknowledgement arrived.
    private var closed: Set<Statement.Subject>?

    public init() {}

    /// Not at the hub yet.
    public func unsent(_ subject: Statement.Subject) -> Statement? { waiting.first { $0.statement.subject == subject }?.statement }

    /// Nothing waiting, taken or lost.
    var isEmpty: Bool { waiting.isEmpty && taken.isEmpty && lost.isEmpty }
    /// Everything still to send, the oldest first.
    public var changes: [Change] { waiting }
    var next: Change? { waiting.first }

    /// An automation's answer is on top of nothing the person said by hand.
    public func isByHand(_ subject: Statement.Subject) -> Bool { waiting.contains { $0.statement.subject == subject && $0.isAuto != true } }

    /// Said here: still to send, or taken lately.
    public func isSaid(_ subject: Statement.Subject) -> Bool {
        unsent(subject) != nil || taken.contains { $0.change.statement.subject == subject }
    }

    /// The hub doesn't have it and won't. A notice just shows as not acknowledged again: nobody relied on it.
    private mutating func giveUp(_ subject: Statement.Subject) -> End {
        if subject.isNotice { return .settled }
        lost.insert(subject)
        return .lost
    }

    public mutating func say(_ statement: Statement, at tap: Tap = .now, isUncompared: Bool = false, isAuto: Bool = false) {
        // (acknowledged once, however often it is pressed: the first tap counts)
        if statement.subject.isNotice, isSaid(statement.subject) { return }
        count += 1
        // (an automation saying something doesn't take away the word of an answer by hand that was lost)
        if !isAuto {
            lost.remove(statement.subject)
            closed?.remove(statement.subject)
            // (answered: "this is a call now, answer it" has been done)
            if case .answer(_, let call, _) = statement { lost.remove(.notice(call)) }
        }
        waiting.removeAll { $0.statement.subject == statement.subject }
        taken.removeAll { $0.change.statement.subject == statement.subject }
        waiting.append(Change(statement: statement, count: count, tap: tap, isUncompared: isUncompared ? true : nil, isAuto: isAuto ? true : nil))
    }

    /// Whether something waits that the phone hasn't been asked about yet: once for each thing said, also across restarts.
    mutating func watch() -> Bool {
        guard let newest = waiting.map(\.count).max(), newest > watched ?? 0 else { return false }
        watched = newest
        return true
    }

    /// It turns out not to need saying: the hub has it already.
    public mutating func withdraw(_ change: Change) { waiting.removeAll { $0 == change } }

    /// What became of a change.
    public enum Outcome: Equatable, Sendable {
        /// The hub's value now is this one, of that time; nil when it has run out since.
        case taken(at: Date?)
        /// Something else stands, of that time; nil when nothing does. `now`: the hub's clock.
        case other(at: Date?, now: Date)
        /// The hub knows another change by this count.
        case countUsed
        /// It won't ever take it: the call is closed, or it's too late.
        case refused
        /// Refused because the call is closed.
        case closed
        /// An automation's answer the hub won't take for this call.
        case notTaken
        /// Acknowledged, but it is a call now: the person has to be told, and to answer it.
        case notANotice
    }

    /// Whether that was the end of a change.
    public enum End: Sendable {
        /// The hub has it, or something newer the person said on another phone.
        case settled
        /// To be sent once more.
        case again
        /// The hub doesn't have it and won't.
        case lost
    }

    /// `last`: the highest count the hub has from this phone.
    @discardableResult
    public mutating func heard(_ outcome: Outcome, of change: Change, last: Int?, at now: Tap = .now) -> End {
        count = max(count, last ?? 0)
        // (said something else about it meanwhile)
        guard let place = waiting.firstIndex(where: { $0.count == change.count && $0.statement == change.statement }) else { return .settled }
        // (an automation's, and taking one back: nothing to insist on, and what to tell is not "wasn't recorded")
        if change.isFinalWhenRefused {
            switch outcome {
            case .other, .refused, .closed, .notTaken:
                waiting.remove(at: place)
                return .lost
            case .countUsed where change.isAgain:
                waiting.remove(at: place)
                return .lost
            default: break
            }
        }
        switch outcome {
        case .taken(let time):
            waiting.remove(at: place)
            if let time { taken.append(Taken(change: change, at: time)) }
            return .settled
        case .closed where change.statement.subject.isNotice:
            // (told, as the design says: the person thinks they have acknowledged it)
            waiting.remove(at: place)
            lost.insert(change.statement.subject)
            closed = (closed ?? []).union([change.statement.subject])
            return .lost
        case .refused, .closed, .notTaken:
            waiting.remove(at: place)
            return giveUp(change.statement.subject)
        case .notANotice:
            waiting.remove(at: place)
            lost.insert(change.statement.subject)
            return .lost
        case .other(let time, let hubNow):
            // Newer than the tap (less what a request takes): said on another phone. Else only this phone's count was behind.
            let tapped = hubNow.addingTimeInterval(-change.tap.age(at: now))
            if time.map({ $0 >= tapped.addingTimeInterval(-1) }) ?? false {
                waiting.remove(at: place)
                return .settled
            }
            fallthrough
        case .countUsed:
            if change.isAgain {
                waiting.remove(at: place)
                return giveUp(change.statement.subject)
            }
        }
        count += 1
        waiting[place].count = count
        waiting[place].isAgain = true
        return .again
    }

    /// The hub's list said this of the person's own value: nil when it has none. Not for a list asked for before the last
    /// change was taken. Whether something is to be sent again.
    @discardableResult
    public mutating func saw(_ subject: Statement.Subject, at time: Date?, last: Int?, now: Tap = .now) -> Bool {
        count = max(count, last ?? 0)
        guard let place = taken.firstIndex(where: { $0.change.statement.subject == subject }) else { return false }
        let mine = taken[place]
        // (a millisecond: times cross as fractions)
        if let time, time >= mine.at.addingTimeInterval(-0.001) { return false }
        // The hub was brought back from a copy that hadn't heard of it.
        taken.remove(at: place)
        // (nor an automation's: missing may mean the person took it back)
        guard mine.change.isAuto != true, !mine.change.isAgain, mine.change.tap.age(at: now) < Self.limit, unsent(subject) == nil else { return false }
        var change = mine.change
        change.isAgain = true
        waiting.append(change)
        return true
    }

    /// Too old to send, or to matter. What it returns was never sent.
    @discardableResult
    public mutating func dropOld(at now: Tap = .now) -> [Statement] {
        let old = waiting.filter { $0.tap.age(at: now) >= Self.limit }
        waiting.removeAll { old.contains($0) }
        taken.removeAll { $0.change.tap.age(at: now) >= Self.limit }
        lost.formUnion(old.map(\.statement.subject).filter { !$0.isNotice })
        return old.map(\.statement)
    }

    /// The person has seen that it wasn't recorded.
    mutating func seen(_ subject: Statement.Subject) {
        lost.remove(subject)
        closed?.remove(subject)
    }

    public func isClosed(_ subject: Statement.Subject) -> Bool { closed?.contains(subject) == true }

    /// This one was kept from an earlier run, and `later` was said before it could be read.
    func adding(_ later: Outbox) -> Outbox {
        var both = self
        for change in later.waiting {
            let isUncompared = change.isUncompared == true
            // (the same answer from before, maybe with its rig, goes instead of a tap on an alert)
            if isUncompared, case .answer(let answer, _, _) = change.statement, case .answer(answer, _, _)? = both.unsent(change.statement.subject) { continue }
            if change.isAuto == true, both.isByHand(change.statement.subject) { continue }
            both.say(change.statement, at: change.tap, isUncompared: isUncompared, isAuto: change.isAuto == true)
        }
        both.lost.formUnion(later.lost)
        if let closed = later.closed { both.closed = (both.closed ?? []).union(closed) }
        both.person = later.person ?? both.person
        return both
    }

    /// Signed out. The count goes on: to the hub this stays the same phone.
    public mutating func forget() { (waiting, taken, lost, person, closed) = ([], [], [], nil, nil) }
}
