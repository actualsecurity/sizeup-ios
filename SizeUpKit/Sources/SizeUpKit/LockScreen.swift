import Foundation
import SizeUpLock

/// What the person has said of one call, as far as the phone knows.
public struct CardAnswer: Hashable, Sendable {
    public let mine: Statement.Answer?
    /// The answer as the app words it, with whether it is still on its way; nil when there is none.
    public let words: String?
    public let coming: Int?

    public init(mine: Statement.Answer?, words: String?, coming: Int?) { (self.mine, self.words, self.coming) = (mine, words, coming) }

    /// From what the hub has, when it was read, and an answer given on this phone and not sent yet: that one goes over
    /// the hub's. Nil when neither says anything.
    public static func known(unsent: Statement.Answer?, isWithdrawn: Bool = false, isStuck: Bool, mine: Statement.Answer?, coming: Int?, isRead: Bool,
                             title: (Statement.Answer) -> String) -> CardAnswer? {
        // (taken back on this phone: no answer, whatever the hub still has)
        if isWithdrawn { return CardAnswer(mine: nil, words: nil, coming: coming) }
        if let unsent { return CardAnswer(mine: unsent, words: "\(title(unsent)) · \(isStuck ? "not sent" : "sending")", coming: coming) }
        return isRead ? CardAnswer(mine: mine, words: mine.map(title), coming: coming) : nil
    }
}

extension LockedCard {
    /// Whether there is more to say than when a test was put up over `last` (the app's own card) or, when the app hasn't
    /// made one since it started, than what the test itself shows under its "TEST".
    private func isNews(after last: LockedCard?, under test: LockedCard) -> Bool {
        if let last { return last.calls != calls || last.alarm != alarm || last.more != more }
        if test.isBareTest || test.calls.count != calls.count || test.more != more || test.alarm != alarm { return true }
        return zip(test.calls, calls).contains { shown, now in
            // (a long type is cut to make room for the word)
            let isSameType = now.type == shown.plainType || (shown.type.count >= 60 && now.type.hasPrefix(shown.plainType))
            return shown.id != now.id || shown.address != now.address || shown.isEmergency != now.isEmergency || !isSameType
        }
    }

    /// What the next card is made from: what is up or the last one made, whichever is newer, and never a test. `declined`
    /// is the app's own: a push puts a card up without it.
    public static func basis(up: LockedCard?, last: LockedCard?, declined: [String: Bool]) -> LockedCard? {
        let real = up.flatMap { $0.isTest ? nil : $0 }
        var card = real
        if let last, last.asOf >= (real?.asOf ?? 0) { card = last }
        if card == nil, !declined.isEmpty { card = LockedCard(calls: [], asOf: 0) }
        card?.declined = declined
        return card
    }

    /// The card with what this phone has of one of its calls and hasn't sent, with nothing read; nil when that changes nothing.
    public func saying(_ id: String, _ answer: CardAnswer) -> LockedCard? {
        guard let at = calls.firstIndex(where: { $0.id == id }) else { return nil }
        var new = self
        (new.calls[at].answer, new.calls[at].isGoing) = (answer.words ?? "", answer.mine != nil && answer.mine != .notComing)
        return new == self ? nil : new
    }

    /// What to do with a card just made.
    public enum Step: Equatable, Sendable {
        /// Made from a list older than what is up says: nothing is to be taken from it.
        case ignore
        case keep, takeDown, update, start, forget
    }

    /// `up`: the card on the lock screen. `last`: the one made before this. `isOn`: one is up or wanted; `isWanted`: the
    /// person asked for it and it hasn't started. `isOpening`: the app has just come on screen.
    public func step(over up: LockedCard?, after last: LockedCard?, isOn: Bool, isWanted: Bool, isLeaving: Bool = false,
                     isOpening: Bool = false) -> Step {
        // (`up` is updated a moment after `last` is made: the newer of the two counts. A test was never read, and puts
        // nothing out of date)
        if let up, asOf < max(up.isTest ? 0 : up.asOf, last?.asOf ?? 0) { return .ignore }
        if calls.isEmpty { return isOn ? .takeDown : .keep }
        if let up {
            guard up.isTest else { return replaces(up, isLeaving: isLeaving) ? .update : .keep }
            // A test stays long enough to be seen, also while the phone is being locked: it gives way when the app is
            // opened, when there is something new to say, or after a minute.
            return isOpening || isNews(after: last, under: up) || asOf - up.asOf >= 60 ? .update : .keep
        }
        // (the card went because the person isn't coming to what was open, and that is now an emergency)
        let isBack = last.map { $0.calls.isEmpty } == true && calls.contains { last?.declined[$0.id] != nil && declined[$0.id] != nil }
        return isWanted || isBack ? .start : .forget
    }
}

extension LockedCard {
    /// The calls the card lists. A third and later are only counted.
    public static let shown = 2

    /// The card for the open calls, as read at `asOf`; nil until they have been read, so that a read that failed never
    /// says there are none. With no call left for it, its `calls` are empty.
    ///
    /// `answers`: a call missing here isn't known, and keeps what `previous` said of it. `declining`: calls the person
    /// has just said they aren't coming to. A notice never shows (an emergency is never one).
    public static func of(_ open: [SizeUp], asOf: Date?, answers: [SizeUp.ID: CardAnswer], alarms: [SizeUpKit.Alarm],
                          previous: LockedCard? = nil, declining: Set<SizeUp.ID> = []) -> LockedCard? {
        guard let asOf else { return nil }
        var declined: [String: Bool] = [:], calls: [LockedCall] = []
        for call in open where call.isOpen {
            let answer = answers[call.id], last = previous?.calls.first { $0.id == call.id }
            let was = previous?.declined[call.id]
            let isNotComing = declining.contains(call.id) || (answer.map { $0.mine == .notComing } ?? (was != nil))
            if isNotComing {
                // (said again, of the emergency it now is: that one counts)
                let wasEmergency = declining.contains(call.id) ? call.isEmergency : was ?? call.isEmergency
                declined[call.id] = wasEmergency
                guard call.isEmergency, !wasEmergency else { continue }
            }
            if call.isNotice { continue }
            var shown = LockedCall(call)
            // (only the hub says it: kept as its last push had it)
            shown.rigs = last?.rigs
            if isNotComing {
                (shown.answer, shown.coming) = (answer?.words ?? last?.answer ?? "Not coming", answer?.coming ?? last?.coming)
            } else if let answer {
                (shown.answer, shown.coming) = (answer.words ?? "", answer.coming)
                shown.isGoing = answer.mine != nil
            } else if let last {
                (shown.answer, shown.coming, shown.isGoing) = (last.answer, last.coming, last.isGoing)
            }
            calls.append(shown)
        }
        calls.sort { a, b in
            (a.isGoing ? 0 : 1, a.isEmergency ? 0 : 1, -a.opened, a.id) < (b.isGoing ? 0 : 1, b.isEmergency ? 0 : 1, -b.opened, b.id)
        }
        return LockedCard(calls: Array(calls.prefix(shown)), more: max(0, calls.count - shown), asOf: asOf.timeIntervalSince1970,
                          // (whichever call it is on: a mayday is over every screen)
                          alarm: alarms.first(where: \.isUrgent).map(LockedCard.Alarm.init), declined: declined)
    }
}

extension LockedCall {
    public init(_ call: SizeUp) {
        // Anyone can read it: never the apartment, and words for an address (typed, paged) only where they are on the map.
        self.init(id: call.id, type: call.kind, address: call.point == nil ? "" : call.street, isEmergency: call.isEmergency,
                  opened: call.isTimeUnknown ? 0 : call.created.timeIntervalSince1970)
    }
}

extension LockedCard.Alarm {
    /// Who was talking and what was said stay in the app.
    init(_ alarm: SizeUpKit.Alarm) {
        let what = switch alarm.kind {
        case .mayday: alarm.isUnconfirmed ? "MAYDAY (not confirmed)" : "MAYDAY"
        case .button: "Emergency button"
        case .aircraft: "Aircraft emergency"
        }
        self.init(words: [what, alarm.channel].filter { !$0.isEmpty }.joined(separator: " · "), isDrill: alarm.isDrill)
    }
}

extension Coming {
    /// On the way or there.
    public var onTheWay: Int { count(.toStation) + count(.toScene) + count(.arrived) }
}

extension SizeUp {
    /// Whether a call is over, going by a list of the open calls read at `asOf`. `opened`: the call as read by itself.
    public static func isOver(_ id: ID, open calls: [SizeUp], asOf: Date, opened: SizeUp?) -> Bool {
        if let call = calls.first(where: { $0.id == id }) { return !call.isOpen }
        // (read by itself since the list was: that is newer)
        if let opened, opened.asOf > asOf { return !opened.isOpen }
        return true
    }

    /// The open calls: the list's, and any read by itself since the list was.
    public static func open(_ calls: [SizeUp], asOf: Date, opened: [ID: SizeUp]) -> [SizeUp] {
        let newer = opened.values.filter { one in one.asOf > asOf && !calls.contains { $0.id == one.id } }
        return (calls + newer.sorted { $0.id < $1.id }).filter { !isOver($0.id, open: calls, asOf: asOf, opened: opened[$0.id]) }
    }
}
