/// What is still missing before iOS will tell the app of regions while it is closed; nothing to say when nothing is.
public enum LocationNeed: Equatable, Sendable {
    /// Location is off for the app.
    case allowed
    /// Allowed only while the app is open.
    case always
    /// Only the neighbourhood is given: no use among firehouses.
    case precise

    /// As a check says it to the hub.
    public var word: String {
        switch self {
        case .allowed: "off"
        case .always: "always"
        case .precise: "precise"
        }
    }

    /// Nil also while iOS hasn't asked yet: there is nothing for the person to do about that.
    public init?(isAsked: Bool, isAllowed: Bool, isAlways: Bool, isPrecise: Bool) {
        guard isAsked else { return nil }
        if !isAllowed { self = .allowed }
        else if !isAlways { self = .always }
        else if !isPrecise { self = .precise }
        else { return nil }
    }
}
