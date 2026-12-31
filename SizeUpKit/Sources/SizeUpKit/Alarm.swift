import Foundation
import SizeUpAPI

/// A mayday heard, an emergency button, an aircraft emergency.
public struct Alarm: Hashable, Sendable, Identifiable {
    public enum Stage: Hashable, Sendable {
        /// Nobody has acknowledged it.
        case raised
        /// Someone has seen it. That is not over: only the all clear is.
        case acknowledged(by: String)
        case cleared(by: String)
        /// It ended by itself: an aircraft stopped sending its emergency code.
        case ended
    }

    /// Most pressing first.
    public enum Kind: Int, Sendable, Comparable {
        /// Heard on a fire channel: "mayday", "firefighter down", "PAR … missing".
        case mayday
        case button
        /// From public aircraft data. Not an official notice.
        case aircraft
        public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    public let id: String
    public let kind: Kind
    /// "Mayday", "Emergency button".
    public let what: String
    /// The talker as the console labels it; empty when not known.
    public let who: String
    public let channel: String
    /// What was heard, or what is known of the aircraft; empty for a button.
    public let words: String
    public let at: Date?
    public let isDrill: Bool
    /// Someone else's, or for information: never a banner over everything.
    public let isNotice: Bool
    public let stage: Stage
    public let callID: SizeUp.ID?
    /// A mayday only one speech model heard. It is as pressing as any: only its words say so.
    public let isUnconfirmed: Bool

    /// Not over yet: no all clear, and it hasn't ended by itself.
    public var isOpen: Bool {
        switch stage {
        case .raised, .acknowledged: true
        case .cleared, .ended: false
        }
    }

    /// Whether one is open on any of these calls.
    public static func isOpen(_ alarms: [Alarm], on calls: some Collection<SizeUp.ID>) -> Bool {
        alarms.contains { alarm in alarm.isOpen && alarm.callID.map(calls.contains) ?? false }
    }

    /// Whether it belongs over every screen until it is over.
    public var isUrgent: Bool {
        switch stage {
        case .raised: !isNotice
        // (an aircraft gets no all clear: nothing would ever end it)
        case .acknowledged: !isNotice && kind != .aircraft
        case .cleared, .ended: false
        }
    }
}

extension Alarm {
    /// The hub's `clear_by` on a mayday it ended itself (sizeup's `WORD_GONE`): no person.
    private static let endedByHub = "new transcript: no mayday"

    /// "Mayday"; of one that isn't confirmed, "MAYDAY (not confirmed)". The hub may have written the mark already.
    private static func said(_ what: String, isUnconfirmed: Bool) -> String {
        var said = what.prefix(1).uppercased() + what.dropFirst()
        guard isUnconfirmed else { return said }
        if said.hasPrefix("Mayday") { said = "MAYDAY" + said.dropFirst("Mayday".count) }
        return said.contains("(not confirmed)") ? said : "\(said) (not confirmed)"
    }

    /// The real before drills, then what nobody has acknowledged, then a mayday before a button however new.
    private var rank: Int { (isDrill ? 100 : 0) + (stage == .raised ? 0 : 10) + kind.rawValue }

    static func inOrder(_ alarms: [Alarm]) -> [Alarm] {
        alarms.sorted { ($0.rank, $1.at ?? .distantPast) < ($1.rank, $0.at ?? .distantPast) }
    }

    init(_ alarm: Components.Schemas.Alarm) {
        id = alarm.id
        kind = if alarm.source == "adsb" { .aircraft }
            else if alarm.what.lowercased().hasPrefix("emergency button"), !alarm.what.contains(" + ") { .button }  // ("emergency button + mayday")
            else { .mayday }
        // (a person's all clear settles it, whatever else the hub sends: only its own ending leaves it unconfirmed)
        let isSettled = alarm.clearAt != nil && alarm.clearBy != Self.endedByHub
        isUnconfirmed = !isSettled && alarm.unconfirmed ?? false
        what = Self.said(isSettled ? alarm.what.replacing(" (not confirmed)", with: "") : alarm.what, isUnconfirmed: isUnconfirmed)
        who = alarm.who
        channel = alarm.channel
        words = alarm.text
        at = (alarm.at ?? alarm.createdAt).map(Date.init(timeIntervalSince1970:))
        isDrill = alarm.drill
        isNotice = alarm.level == "notice"
        stage = if alarm.clearAt != nil { .cleared(by: alarm.clearBy) }
            else if alarm.source == "adsb", alarm.ackBy.hasPrefix("ADS-B:") { .ended }
            else if alarm.ackAt != nil { .acknowledged(by: alarm.ackBy) }
            else { .raised }
        callID = alarm.incidentId
    }
}
