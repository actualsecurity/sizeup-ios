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
    }

    public let id: String
    /// "Mayday", "Emergency button".
    public let what: String
    /// The talker as the console labels it; empty when not known.
    public let who: String
    public let channel: String
    /// What was heard; empty for a button.
    public let words: String
    public let at: Date?
    public let isDrill: Bool
    /// Someone else's, or for information: never a banner over everything.
    public let isNotice: Bool
    public let stage: Stage
    public let callID: SizeUp.ID?

    /// Whether it belongs over every screen until it is over.
    public var isUrgent: Bool {
        if case .cleared = stage { false } else { !isNotice }
    }
}

extension Alarm {
    static func inOrder(_ alarms: [Alarm]) -> [Alarm] {
        alarms.sorted {
            if ($0.stage == .raised) != ($1.stage == .raised) { return $0.stage == .raised }
            return ($0.at ?? .distantPast) > ($1.at ?? .distantPast)
        }
    }

    init(_ alarm: Components.Schemas.Alarm) {
        id = alarm.id
        what = alarm.what.prefix(1).uppercased() + alarm.what.dropFirst()
        who = alarm.who
        channel = alarm.channel
        words = alarm.text
        at = (alarm.at ?? alarm.createdAt).map(Date.init(timeIntervalSince1970:))
        isDrill = alarm.drill
        isNotice = alarm.quiet || alarm.level == "notice"
        stage = if alarm.clearAt != nil { .cleared(by: alarm.clearBy) }
            else if alarm.ackAt != nil { .acknowledged(by: alarm.ackBy) }
            else { .raised }
        callID = alarm.incidentId
    }
}
