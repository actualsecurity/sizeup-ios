import Foundation

/// What is said of location sharing on the list of calls, each once: the question itself; after a yes, iOS's question
/// where it was never asked, or "Always"; or that the iPhone refuses location.
public enum RigAsk: Equatable, Sendable {
    case share, allow, always, off

    /// `isQuiet`: nothing of ours is going on. `isAlertsAsked`: the question about alerts goes first.
    public init?(share: RigShare, isAnswered: Bool, isAlways: Bool, isAllowOffered: Bool, isAlwaysOffered: Bool, isOffClosed: Bool,
                 isAlertsAsked: Bool, isQuiet: Bool) {
        guard isQuiet, isAlertsAsked, share.removing == nil else { return nil }
        switch (share.consent, share.location) {
        case (.unasked, _) where !isAnswered: self = .share
        case (.on, .off) where !isOffClosed: self = .off
        case (.on, .unasked) where !isAllowOffered: self = .allow
        case (.on, .granted) where !isAlways && !isAlwaysOffered, (.on, .imprecise) where !isAlways && !isAlwaysOffered: self = .always
        default: return nil
        }
    }
}

/// When a question may take a place among rows the person taps: as the list comes up, or once it has lain still.
public struct QuietPlace: Sendable {
    static let still: TimeInterval = 60

    public private(set) var isPlaced = false
    private var isOpening = true
    private var rows: [String] = []
    private var since: Date?

    public init() {}

    /// The app left the screen: the next look at it is an opening.
    public mutating func left() { self = QuietPlace() }

    /// `isRead`: what is on the list is the hub's word of just now. `rows`: what is on it.
    public mutating func look(isQuiet: Bool, isRead: Bool, rows: [String], at now: Date) {
        guard isRead else { return }
        let opening = isOpening
        isOpening = false
        if !isQuiet {
            (isPlaced, since) = (false, now)
        } else if opening {
            isPlaced = true
        } else if since == nil || rows != self.rows {
            since = now
        } else if let since, now.timeIntervalSince(since) >= Self.still {
            isPlaced = true
        }
        self.rows = rows
    }
}

extension RigShare {
    /// Only on the way to the firehouse, and shown so: nothing to do or to watch, so a quiet line says it.
    public var isShownOnTheWay: Bool {
        guard isReading, let rig else { return false }
        return rig.isChoice && !rig.asks && rig.phase == .onWay
    }
}
