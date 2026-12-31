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

/// Whether iOS lets the app run when it is off screen. Without that it doesn't wake the app at the edge of a circle
/// (Apple's Region Monitoring guide), so automatic duty neither starts nor ends while the app is closed.
public enum BackgroundRefresh: Equatable, Sendable {
    case on
    /// Switched off, for this app or the whole phone: the person can switch it on.
    case off
    /// Low Power Mode is on. It holds refresh back for a while and nobody switched anything off; what iOS reports
    /// meanwhile isn't taken for the person's own setting.
    case lowPower
    /// A managed or a child's phone: the person can't change it.
    case restricted

    public init(isAvailable: Bool, isRestricted: Bool, isLowPower: Bool) {
        self = isRestricted ? .restricted : isLowPower ? .lowPower : isAvailable ? .on : .off
    }
}

/// What the person has to put right for automatic duty, one thing at a time: location first. Only what they can change.
public enum DutyLack: Equatable, Sendable {
    case location(LocationNeed)
    case refresh

    /// Nil while it isn't on: who switched it off isn't bothered.
    public init?(isOn: Bool, location: LocationNeed?, refresh: BackgroundRefresh) {
        guard isOn else { return nil }
        if let location { self = .location(location) }
        else if refresh == .off { self = .refresh }
        else { return nil }
    }
}
