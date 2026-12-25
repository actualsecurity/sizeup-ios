import Foundation
import SizeUpLock

extension LockedCall {
    /// `alarms`: as the hub client orders them. `asOf`: the hub's clock when the calls and alarms were last read.
    public init(_ call: SizeUp, answer: String?, coming: Int?, alarms: [SizeUpKit.Alarm], asOf: Date) {
        // Anyone can read it: never the apartment, and words for an address (typed, paged) only where they are on the map.
        self.init(type: call.kind, address: call.point == nil ? "" : call.street, isEmergency: call.isEmergency, opened: call.created.timeIntervalSince1970,
                  asOf: asOf.timeIntervalSince1970, answer: answer, coming: coming,
                  // (whichever call it is on: a mayday is over every screen)
                  alarm: alarms.first(where: \.isUrgent).map(LockedCall.Alarm.init))
    }
}

extension LockedCall.Alarm {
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
}
