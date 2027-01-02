import Foundation

/// Which mark a place gets on the call's map.
public enum MapSign: Hashable, Sendable {
    case call
    case preplan(PreplanKind)
    case hydrant(HydrantSign)
    case firehouse
    /// Of the layers built into the app.
    case layer(MapLayers.Mark)
}

/// The kinds of pre-plan point, as the hub codes them. One this version doesn't know is `other`.
public enum PreplanKind: String, CaseIterable, Sendable {
    case knoxBox = "knox_box", fdc, standpipeRiser = "standpipe_riser", sprinklerValve = "sprinkler_valve",
         alarmPanel = "alarm_panel", gasShutoff = "gas_shutoff", electricShutoff = "electric_shutoff",
         waterShutoff = "water_shutoff", elevator, roofAccess = "roof_access", gateAccess = "gate_access",
         hazmatStorage = "hazmat_storage", solarDisconnect = "solar_disconnect", other

    public init(code: String) { self = Self(rawValue: code) ?? .other }

    /// What can hurt, or what is reached for to stop it: never put under another mark's sign.
    public var isHazard: Bool {
        switch self {
        case .hazmatStorage, .gasShutoff, .electricShutoff, .waterShutoff, .solarDisconnect, .fdc, .knoxBox: true
        default: false
        }
    }
}

/// A hydrant's mark: the hydrant in its class's color, what marks it out, and the words under it.
public struct HydrantSign: Hashable, Sendable {
    /// "AA", "A", "B" or "C"; nil when not known, or when it gives no water.
    public let rating: String?
    /// Nobody has tested it: a star on the mark and the class's color, no letter in the words. Its card says it.
    public let isAssumed: Bool
    /// Look before relying on it: an amber dot, and a warning sign in the words.
    public let isRestricted: Bool
    /// Out of service or dry: a hollow mark crossed out, and the word.
    public let isOut: Bool
    /// The one to drive to: drawn larger, its words reversed.
    public let isLeast: Bool
    /// "210 ft A", "⚠ 330 ft" (assumed), "OOS", "DRY".
    public private(set) var words: String
    /// The class alone, without the hose's length.
    public var withoutWords: HydrantSign {
        var sign = self
        sign.words = ""
        return sign
    }

    /// A sign made of what it says: for the proof map's invented hydrants.
    public init(rating: String?, isLeast: Bool, isOut: Bool = false, words: String = "") {
        (self.rating, self.isAssumed, self.isRestricted, self.isOut, self.isLeast, self.words) = (rating, false, false, isOut, isLeast, words)
    }

    public init(_ hydrant: Hydrant, isLeast: Bool) {
        isOut = hydrant.status.hasNoWater
        isRestricted = hydrant.status.isDoubtful
        self.isLeast = isLeast && !isOut
        let (rating, isAssumed): (String?, Bool) = switch hydrant.grade {
        case .tested(let name): (name, false)
        case .assumed(let name): (name, true)
        case .notKnown: (nil, false)
        }
        self.rating = isOut ? nil : rating
        self.isAssumed = !isOut && isAssumed
        words = if isOut {
            hydrant.status == .dry ? "DRY" : "OOS"
        } else {
            [hydrant.status.isDoubtful ? "⚠\u{FE0E}" : nil, // (on the map with no call there is nothing to route to, and nothing to say of it)
             hydrant.lay.map { "\($0.feet) ft" } ?? (hydrant.straightFeet > 0 ? "no route" : nil),
             isAssumed ? nil : rating].compactMap(\.self).joined(separator: " ")
        }
    }
}
