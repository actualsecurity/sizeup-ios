import Foundation
import SizeUpLock

extension Glance {
    /// Whether the Home Screen says where a call is. It does, as the alert on a locked phone does.
    static let showsAddress = true
    private static let shown = 2

    /// From what the app knows. `last`: what was written before, whose hazard and count stay where nothing newer is known.
    /// `clockAhead`: how far the hub's clock is ahead of this phone's.
    public init(calls: [SizeUp], opened: [SizeUp.ID: SizeUp], coming: [SizeUp.ID: Coming], alarms: [SizeUpKit.Alarm],
                roster: Roster?, mine: Mine?, asOf: Date, clockAhead: TimeInterval, last: Glance?) {
        // (a notice is nobody's call, and never shows as one)
        let open = calls.calls.filter(\.isOpen).sorted { ($0.isEmergency ? 0 : 1, $1.created) < ($1.isEmergency ? 0 : 1, $0.created) }
        let first = open.prefix(Self.shown).map { call in
            let before = last?.calls.first { $0.id == call.id }
            let hazard = opened[call.id].map { $0.facts[.hazards]?.first.map(Self.words) }
            return Call(
                id: call.id, type: call.kind,
                // (as on the lock screen: never the apartment, and words for an address only where they are on the map)
                address: Self.showsAddress && call.point != nil ? call.street : "",
                opened: call.isTimeUnknown ? 0 : call.created.timeIntervalSince1970 - clockAhead, isEmergency: call.isEmergency,
                hazard: hazard ?? before?.hazard,
                // (the line is cut at its end: one that isn't confirmed goes first, so its words aren't what is cut off)
                units: call.units.filter { $0.progress == .responding || $0.progress == .onScene }
                    .sorted { $0.isUnconfirmed && !$1.isUnconfirmed }.map { $0.isUnconfirmed ? "\($0.name) not confirmed" : $0.name },
                coming: coming[call.id]?.onTheWay ?? before?.coming)
        }
        let now = asOf.timeIntervalSince1970
        self.init(asOf: now, calls: first, more: open.count - first.count, alarm: alarms.first(where: \.isUrgent).map(LockedCard.Alarm.init),
                  duty: roster?.onDuty(at: asOf.addingTimeInterval(clockAhead)).map {
                      Member(name: $0.member.name, until: $0.until.map { $0.timeIntervalSince1970 - clockAhead })
                  },
                  mine: mine)
    }

    private static func words(_ hazard: Fact) -> String {
        let words = hazard.text.isEmpty ? hazard.title : "\(hazard.title): \(hazard.text)"
        if let other = hazard.atAddress { return "At \(other): \(words)" }
        // (found by the map, not the address: it may be next door's)
        return hazard.nearby == nil ? words : "Nearby: \(words)"
    }
}

extension Glance.Mine {
    /// The person's duty for the copy. `read`: as the hub just gave it; nil when it couldn't be read, and then `last` stays.
    /// `unsent`: a duty change said on this phone and still on its way.
    public static func kept(read: Self?, unsent: Statement?, last: Self?) -> Self? {
        // (one that has gone since: what stood before it may not stand now)
        guard var mine = read ?? (unsent == nil && last?.isUnsent == true ? nil : last) else {
            return unsent == nil ? nil : Self(isOn: false, until: nil, isUnsent: true)
        }
        mine.isUnsent = unsent != nil
        return mine
    }
}
