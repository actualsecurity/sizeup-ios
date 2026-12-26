import Foundation
import SizeUpLock

/// What the person has said of one call, as far as the phone knows.
public struct CardAnswer: Hashable, Sendable {
    public let mine: Statement.Answer?
    /// The answer as the app words it, with whether it is still on its way; nil when there is none.
    public let words: String?
    public let coming: Int?

    public init(mine: Statement.Answer?, words: String?, coming: Int?) { (self.mine, self.words, self.coming) = (mine, words, coming) }
}

extension LockedCard {
    /// The calls the card lists. A third and later are only counted.
    public static let shown = 2

    /// The card for the open calls, as read at `asOf`; nil until they have been read, so that a read that failed never
    /// says there are none. With no call left for it, its `calls` are empty.
    ///
    /// `answers`: a call missing here isn't known, and keeps what `previous` said of it. `declining`: calls the person
    /// has just said they aren't coming to. `notices` never show, unless they are emergencies.
    public static func of(_ open: [SizeUp], asOf: Date?, answers: [SizeUp.ID: CardAnswer], alarms: [SizeUpKit.Alarm],
                          notices: Set<SizeUp.ID> = [], previous: LockedCard? = nil, declining: Set<SizeUp.ID> = []) -> LockedCard? {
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
            if notices.contains(call.id), !call.isEmergency { continue }
            var shown = LockedCall(call)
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

    /// A card from before cards named their calls, given the name it was started with.
    public func naming(_ call: String) -> LockedCard {
        var card = self
        if card.calls.count == 1, card.calls[0].id.isEmpty { card.calls[0].id = call }
        return card
    }
}

extension LockedCall {
    public init(_ call: SizeUp) {
        // Anyone can read it: never the apartment, and words for an address (typed, paged) only where they are on the map.
        self.init(id: call.id, type: call.kind, address: call.point == nil ? "" : call.street, isEmergency: call.isEmergency,
                  opened: call.created.timeIntervalSince1970)
    }
}

extension LockedCard.Alarm {
    /// Who was talking and what was said stay in the app.
    init(_ alarm: SizeUpKit.Alarm) {
        let what = switch alarm.kind {
        case .mayday: "MAYDAY"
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
