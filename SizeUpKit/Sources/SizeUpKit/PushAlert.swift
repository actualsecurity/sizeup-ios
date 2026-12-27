import Foundation

/// An alert as the hub sends it to a locked phone (sizeup docs/mobile-api.md 4.3). All it says is in it: nothing is
/// fetched to show one.
public struct PushAlert: Hashable, Sendable, Identifiable {
    public enum Kind: String, Sendable { case dispatch, prealert, emergency, aircraft, radio, other }
    public enum Phase: String, Sendable { case new, changed, ended }

    /// The same for every change of one alert: iOS keeps one notification for it.
    public let id: String
    /// Counts up with each change of the alert.
    public let rev: Int
    public let kind: Kind
    public let phase: Phase
    public let title, body: String
    /// The call to open; none yet for a phone ringing.
    public let callID: SizeUp.ID?
    public let at, expires: Date
    public let isDrill, isTest: Bool
    /// Of a notice: it is acknowledged, not answered.
    public let isNotice: Bool

    /// Nil for a notification that isn't the hub's. A kind or phase this version doesn't know is still shown.
    public init?(title: String, body: String, userInfo: [AnyHashable: Any]) {
        guard let facts = userInfo["sizeup"] as? [String: Any], let id = facts["id"] as? String, !id.isEmpty,
              let at = facts["at"] as? Double else { return nil }
        self.id = id
        rev = facts["rev"] as? Int ?? 0
        self.title = title
        self.body = body
        isNotice = (userInfo["aps"] as? [String: Any])?["category"] as? String == "notice"
        kind = (facts["kind"] as? String).flatMap(Kind.init) ?? .other
        phase = (facts["phase"] as? String).flatMap(Phase.init) ?? .changed
        callID = (facts["incident"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        self.at = Date(timeIntervalSince1970: at)
        expires = (facts["expires_at"] as? Double).map(Date.init(timeIntervalSince1970:)) ?? self.at
        isDrill = facts["drill"] as? Bool ?? false
        isTest = facts["test"] as? Bool ?? false
    }

    /// The hub's number for the warning of a possible call this is about, as the list of them has it.
    public var incomingPage: String? {
        guard kind == .prealert, !isTest, let mark = id.firstIndex(of: ":") else { return nil }
        let number = id[id.index(after: mark)...].prefix { $0.isASCII && $0.isNumber }
        return number.isEmpty ? nil : String(number)
    }

    /// It is about something heard or seen (`HeardAlert`). Which one, the list says: `HeardAlerts.id(for:)`.
    public var isHeard: Bool {
        (kind == .aircraft || kind == .radio) && !isTest && id.wholeMatch(of: /(aircraft|radio):[0-9]{1,12}|aircraft:squawk-.+/) != nil
    }

    /// Before the alarm's id, where the alert goes by that.
    static let squawk = "aircraft:squawk-"

    /// Of one alert, the later change; of two, the one that began later.
    public func isNewer(than other: PushAlert) -> Bool { id == other.id ? rev >= other.rev : at >= other.at }
}
