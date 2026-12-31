import Foundation

/// What is said of location sharing on the list of calls, each once: the question itself; after a yes, iOS's question
/// where it was never asked, or "Always"; or that the iPhone refuses location. `changed`: asked of whoever already
/// shares, about what is new.
public enum RigAsk: Equatable, Sendable {
    case share, changed, allow, always, off

    /// `isQuiet`: nothing of ours is going on. `isAlertsAsked`: the question about alerts goes first.
    public init?(share: RigShare, isAnswered: Bool, isAlways: Bool, isAllowOffered: Bool, isAlwaysOffered: Bool, isOffClosed: Bool,
                 isAlertsAsked: Bool, isQuiet: Bool, isSaidNo: Bool = false, isKeptOld: Bool = false) {
        guard isQuiet, isAlertsAsked, share.removing == nil else { return nil }
        // (their own no on this phone stands, whatever the hub has of it)
        if share.isYesToOldWords {
            // (kept as it was: not asked again, and what the yes lacks on this phone is still said)
            if !isKeptOld {
                self = .changed
                return
            }
        } else if share.isNewWordingDue, !(isAnswered && isSaidNo) {
            self = .share
            return
        }
        switch (share.consent, share.location) {
        case (.unasked, _) where !isAnswered: self = .share
        case (.on, .off) where !isOffClosed: self = .off
        case (.on, .unasked) where !isAllowOffered: self = .allow
        case (.on, .granted) where !isAlways && !isAlwaysOffered, (.on, .imprecise) where !isAlways && !isAlwaysOffered: self = .always
        default: return nil
        }
    }
}

/// What the yes or no on this phone was said about: the rig's location, or being shown in one's own car while tied to a
/// named rig. The hub asks again when the tie changes, so one "answered" for the phone is not enough.
public struct RigAnswered: Equatable, Sendable {
    public private(set) var of: String?

    public init(of: String? = nil) { self.of = of }

    public func covers(_ share: RigShare) -> Bool { of == Self.subject(share) }

    /// A yes or no that stands is taken for what is asked about now. True: it is something to keep.
    public mutating func look(_ share: RigShare) -> Bool {
        guard share.consent == .on || share.consent == .off, !covers(share) else { return false }
        of = Self.subject(share)
        return true
    }

    private static func subject(_ share: RigShare) -> String {
        guard let rig = share.rig, rig.isSharingOwnCar else { return "" }
        return rig.unit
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
