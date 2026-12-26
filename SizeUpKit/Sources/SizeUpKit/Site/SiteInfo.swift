import Foundation

// What is recorded about a place, and what a person adds to it, outside any call.
//
// The app's own types: the hub's API for this isn't merged yet, so nothing here is a claim about what it serves.
// `SiteHub` is what the app needs of it.

/// What kind of point. A code the hub knows; one this version has no name for is still shown.
public struct SitePointKind: Hashable, Sendable, Codable, Identifiable {
    public let code: String
    public var id: String { code }
    public init(_ code: String) { self.code = code }

    public init(from decoder: any Decoder) throws { code = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: any Encoder) throws {
        var value = encoder.singleValueContainer()
        try value.encode(code)
    }

    /// In the order they are offered: what a crew looks for first, first.
    public static let known = ["elevator", "electrical_room", "gas_shutoff", "water_shutoff", "electric_shutoff", "knox_box",
                               "fdc", "standpipe_riser", "alarm_panel", "stairs", "roof_access", "hazard", "hazmat_storage",
                               "sprinkler_valve", "solar_disconnect", "gate_access", "other"].map(SitePointKind.init)

    public var name: String {
        switch code {
        case "elevator": "Elevator"
        case "electrical_room": "Electrical room"
        case "gas_shutoff": "Gas shutoff"
        case "water_shutoff": "Water shutoff"
        case "electric_shutoff": "Electric shutoff"
        case "knox_box": "Knox box"
        case "fdc": "FDC"
        case "standpipe_riser": "Standpipe"
        case "alarm_panel": "Alarm panel"
        case "stairs": "Stairs"
        case "roof_access": "Roof access"
        case "hazard": "Hazard"
        case "hazmat_storage": "Hazmat storage"
        case "sprinkler_valve": "Sprinkler valve"
        case "solar_disconnect": "Solar disconnect"
        case "gate_access": "Gate access"
        case "other": "Other"
        default: code.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    /// Those offered, as this app orders them, then any it doesn't know.
    public static func offered(_ codes: [String]) -> [SitePointKind] {
        known.filter { codes.contains($0.code) } + codes.map(SitePointKind.init).filter { !known.contains($0) }
    }
}

/// The place a person set: the only position that is ever sent.
public struct SitePlace: Hashable, Sendable, Codable {
    public var latitude, longitude: Double
    /// As it is known: a searched address, or the call's. Empty for a bare spot on the map.
    public var address: String
    /// The call it was added from, when it was.
    public var call: String?

    public init(_ point: Point, address: String = "", call: String? = nil) {
        (latitude, longitude, self.address, self.call) = (point.latitude, point.longitude, address, call)
    }

    public var point: Point { Point(latitude: latitude, longitude: longitude) }
    public var title: String { address.isEmpty ? "Place on the map" : address }

    /// The same building's page, at another spot.
    public func moved(to point: Point) -> SitePlace { SitePlace(point, address: address, call: call) }
}

/// What the hub offers this person. Nil from the hub: nothing is added from this phone.
public struct SiteOffer: Hashable, Sendable, Codable {
    /// The point kinds it takes.
    public var kinds: [String]
    public init(kinds: [String]) { self.kinds = kinds }
}

/// What is already recorded at a place.
public struct SiteRecord: Sendable, Equatable {
    public struct SitePoint: Sendable, Equatable, Identifiable {
        public let id: String
        public let kind: SitePointKind
        public let floor, note: String
        public let point: Point?
        public init(id: String, kind: SitePointKind, floor: String = "", note: String = "", point: Point?) {
            (self.id, self.kind, self.floor, self.note, self.point) = (id, kind, floor, note, point)
        }
    }

    public struct Photo: Sendable, Equatable, Identifiable {
        public let id, title, floor, note: String
        public let point: Point?
        /// Degrees from north that the camera faced; nil when nobody said.
        public let heading: Double?
        public init(id: String, title: String = "", floor: String = "", note: String = "", point: Point?, heading: Double? = nil) {
            (self.id, self.title, self.floor, self.note, self.point, self.heading) = (id, title, floor, note, point, heading)
        }

        /// "Rear door · Floor 1 · Faces NE".
        public var facts: String {
            [title, floor.isEmpty ? "" : "Floor \(floor)", heading.map { "Faces \(Heading.name($0))" } ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }

    public struct Plan: Sendable, Equatable, Identifiable {
        public let id, title, floor: String
        public init(id: String, title: String, floor: String = "") { (self.id, self.title, self.floor) = (id, title, floor) }
    }

    /// The building's address as the hub has it; empty when it didn't say.
    public var address: String
    public var points: [SitePoint]
    public var photos: [Photo]
    public var plans: [Plan]

    public init(address: String = "", points: [SitePoint] = [], photos: [Photo] = [], plans: [Plan] = []) {
        (self.address, self.points, self.photos, self.plans) = (address, points, photos, plans)
    }

    public var isEmpty: Bool { points.isEmpty && photos.isEmpty && plans.isEmpty }
}

/// The longest the hub keeps of each, as its pre-plan points and site documents do now.
public enum SiteLimit {
    public static let title = 80, floor = 20, note = 300
    /// A file.
    public static let bytes = 25 * 1024 * 1024
}

/// One thing a person added, as it is kept until the hub has it.
public struct SiteItem: Sendable, Equatable, Codable, Identifiable {
    public enum What: Sendable, Equatable, Codable {
        case point(SitePointKind)
        case photo(title: String, heading: Double?)
        case plan(title: String)
    }

    /// Made up once, when it is added: the hub knows a repeat by it, so that nothing is added twice.
    public let id: String
    public var what: What
    public var place: SitePlace
    public var floor, note: String
    public let added: Date
    /// The hub will not take it. Kept until the person says.
    public var isRefused = false
    /// Who was signed in: nobody else's sign-in sends it.
    public internal(set) var owner = ""

    public init(_ what: What, at place: SitePlace, floor: String = "", note: String = "", id: String = UUID().uuidString.lowercased(), added: Date = .now) {
        (self.what, self.place, self.id, self.added) = (what, place, id, added)
        (self.floor, self.note) = (Self.clip(floor, SiteLimit.floor), Self.clip(note, SiteLimit.note))
        switch what {
        case .photo(let title, let heading): self.what = .photo(title: Self.clip(title, SiteLimit.title), heading: heading.map(Heading.normal))
        case .plan(let title): self.what = .plan(title: Self.clip(title, SiteLimit.title))
        case .point: break
        }
    }

    private static func clip(_ text: String, _ length: Int) -> String { String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(length)) }

    /// "Gas shutoff", "Photo: Rear door".
    public var name: String {
        switch what {
        case .point(let kind): kind.name
        case .photo(let title, _): title.isEmpty ? "Photo" : "Photo: \(title)"
        case .plan(let title): title.isEmpty ? "Plan" : "Plan: \(title)"
        }
    }
}

/// What the app needs of the hub for this.
public protocol SiteHub: Sendable {
    /// Nil when this hub doesn't offer it, or not to this person.
    func offer() async throws(HubFailure) -> SiteOffer?
    func record(at place: SitePlace) async throws(HubFailure) -> SiteRecord
    /// A recorded photo's picture.
    func picture(_ photo: String) async throws(HubFailure) -> Data
    /// A recorded plan, as a PDF or a picture.
    func document(_ plan: String) async throws(HubFailure) -> Data
    /// Sent again with the same `item.id` until answered: it must be taken once. `file`: a photo's JPEG or a plan's PDF.
    /// Throws when it can't be told whether the hub has it: `unreachable` only when there is no way to the hub at all,
    /// `busy` for one that was cut off or took too long.
    func send(_ item: SiteItem, file: Data?) async throws(HubFailure) -> SiteAnswer
}

public enum SiteAnswer: Sendable {
    case taken
    /// It won't ever take this one.
    case refused
}
