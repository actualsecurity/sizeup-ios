/// What is asked of location sharing on the list of calls, once: the question itself, or, after a yes given without it,
/// iOS's "Always".
public enum RigAsk: Equatable, Sendable {
    case share, always

    /// `isQuiet`: nothing of ours is going on. `isAlertsAsked`: the question about alerts goes first.
    public init?(share: RigShare, isAnswered: Bool, isAlways: Bool, isAlwaysOffered: Bool, isAlertsAsked: Bool, isQuiet: Bool) {
        guard isQuiet, isAlertsAsked, share.removing == nil else { return nil }
        switch share.consent {
        case .unasked where !isAnswered: self = .share
        // (off in iOS Settings: only there can it be changed)
        case .on where !isAlwaysOffered && share.location != .off && (share.location == .unasked || !isAlways): self = .always
        default: return nil
        }
    }
}

extension RigShare {
    /// Only on the way to the firehouse, and shown so: nothing to do or to watch, so a quiet line says it.
    public var isShownOnTheWay: Bool {
        guard isReading, let rig else { return false }
        return rig.isChoice && !rig.asks && rig.phase == .onWay
    }
}
