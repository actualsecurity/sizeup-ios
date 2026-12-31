import Foundation
import SizeUpAPI

public struct Hydrant: Hashable, Sendable, Identifiable {
    public enum Status: Hashable, Sendable {
        case inService, outOfService, dry, restricted, notKnown
        /// One this version of the app has no word for: the hub's code.
        case other(String)

        /// Out of service or dry: no water from it.
        public var hasNoWater: Bool { self == .outOfService || self == .dry }

        /// Restricted, or something this version of the app can't judge: look before relying on it.
        public var isDoubtful: Bool {
            switch self {
            case .restricted, .other: true
            case .inService, .notKnown, .outOfService, .dry: false
            }
        }
    }

    /// The class painted on its caps (NFPA 291: AA, A, B, C), and whether anyone has tested it.
    public enum Grade: Hashable, Sendable {
        case tested(String), assumed(String), notKnown
    }

    /// An estimate, along the streets.
    public struct Lay: Hashable, Sendable {
        public let feet: Int
        /// Hydrant first.
        public let path: [Point]
    }

    public let id: String
    /// Empty when it has none.
    public let number: String
    public let status: Status
    public let grade: Grade
    public let gallonsPerMinute: Int?
    /// nil when no way along the streets is known. Then only `straightFeet` is, and it is no hose length.
    public let lay: Lay?
    public let straightFeet: Int
    public let point: Point
}

public struct Water: Hashable, Sendable {
    /// Those that may give water, the least hose first. A hydrant known to give none is never among them.
    public let usable: [Hydrant]
    /// Those that give none: named, so nobody drives to one.
    public let unusable: [Hydrant]

    /// The one whose route is drawn: the least hose to one with nothing against it, else to any that may give water.
    public var best: Hydrant? {
        let reachable = usable.filter { $0.lay != nil }
        return reachable.first { !$0.status.isDoubtful } ?? reachable.first
    }
}

extension Known where Value == Water {
    init(hydrants: Components.Schemas.AroundHydrants?, failed: [String]) {
        self.init(hydrants, "hydrants", failed: failed) { hydrants in
            let near = hydrants.near.map(Hydrant.init), out = hydrants.outOfService.map(Hydrant.init)
            // The hub names one out of service in both lists. Told apart here by status, not by which list it came in.
            let all = near + out.filter { other in !near.contains { $0.id == other.id } }
            return Water(usable: all.filter { !$0.status.hasNoWater }, unusable: all.filter(\.status.hasNoWater))
        }
    }
}

extension Hydrant.Status {
    init(code: String) {
        self = switch code {
        case "in_service": .inService
        case "oos": .outOfService
        case "dry": .dry
        case "restricted": .restricted
        case "unknown", "": .notKnown
        default: .other(code)
        }
    }
}

extension Hydrant.Grade {
    init(tested: String?, assumed: String?) {
        self = if let tested { .tested(tested) } else if let assumed { .assumed(assumed) } else { .notKnown }
    }
}

extension Hydrant {
    init(_ hydrant: Components.Schemas.Hydrant) {
        id = hydrant.id
        number = hydrant.number
        status = Status(code: hydrant.status)
        grade = Grade(tested: hydrant.testedClass, assumed: hydrant.assumedClass)
        gallonsPerMinute = hydrant.flowGpm
        lay = hydrant.lay.map { lay in
            Lay(feet: lay.lengthFt, path: lay.path.compactMap { $0.count >= 2 ? Point($0[1], $0[0]) : nil })
        }
        straightFeet = hydrant.straightFt
        point = Point(latitude: hydrant.lat, longitude: hydrant.lon)
    }
}
