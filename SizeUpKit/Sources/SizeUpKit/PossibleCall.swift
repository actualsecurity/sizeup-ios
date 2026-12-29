import Foundation

/// A warning as everyone signed in sees it: from the station phone, the incoming-page button, or both.
public struct PossibleCall: Equatable, Identifiable, Sendable {
    public let id: String
    public let since: Date
    public let phoneRang: Bool
    /// Who sent the page, "" with no name; nil when only the station phone rang.
    public let sender: String?
    /// What the sender says it may be; nil, and "", when nothing.
    public let typeName: String?
    public let note: String
    public let isCanceled: Bool
    /// How long since the hub was last heard, in tens of seconds, once that is worth saying.
    public let unread: Int?

    /// In the words of the alert on a locked phone: a page that stands says a call is coming, the station phone alone
    /// only that one may be.
    public var title: String {
        if isCanceled { return String(localized: "Possible call canceled") }
        guard sender != nil else { return String(localized: "Possible call") }
        return typeName.map { String(localized: "Incoming call: \($0)") } ?? String(localized: "Incoming call")
    }

    /// A canceled one says so this long.
    static let canceledFor: TimeInterval = 60
    /// Unheard this long, it says how old it is; this long, it is not left standing.
    static let old = 30.0, tooOld = 300.0

    /// The ones to show now, oldest first, but those `except` names (shown to the person otherwise). Time is the hub's,
    /// counted on from when it was heard.
    public static func all(in list: IncomingList?, at instant: ContinuousClock.Instant, calls: Set<SizeUp.ID>, except: Set<String> = []) -> [PossibleCall] {
        guard let list else { return [] }
        let unread = max(0, (instant - list.heard) / .seconds(1))
        guard unread < tooOld else { return [] }
        let now = list.asOf + unread
        return list.items.compactMap { page -> PossibleCall? in
            let isCanceled = page.status == .canceled
            guard isCanceled ? page.canceledAt.map({ now.timeIntervalSince($0) < canceledFor }) == true
                    : page.status == .open && now < page.expires,
                  // (its call is on the list: that takes its place)
                  page.callID.map(calls.contains) != true, !except.contains(page.id) else { return nil }
            return PossibleCall(id: page.id, since: page.at, phoneRang: page.phoneRang,
                                sender: isCanceled ? page.sender : page.by,
                                // (what was said of it leaves with the cancel)
                                typeName: isCanceled ? nil : page.typeName, note: isCanceled ? "" : page.details.note,
                                isCanceled: isCanceled,
                                unread: unread < old ? nil : Int(unread / 10) * 10)
        }
        .sorted { $0.since < $1.since }
    }
}
