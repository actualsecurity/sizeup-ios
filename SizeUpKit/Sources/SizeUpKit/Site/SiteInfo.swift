import Foundation

// What is recorded about a place, and what a person adds to it, outside any call.
//
// The app's own types. `SiteHub` is what the app needs of the hub; `HubSite` gets it from sizeup's API.

/// What kind of point: the hub's code, and its name for it. A code this version has no name for is still shown.
public struct SitePointKind: Hashable, Sendable, Codable, Identifiable {
    public let code: String
    /// The hub's name; nil where it gave only the code.
    public let label: String?
    public var id: String { code }
    public init(_ code: String, label: String? = nil) { (self.code, self.label) = (code, label) }

    /// The hub's names (sizeup's pre-plan kinds), for where it sends only the code.
    private static let names = [
        "knox_box": "Knox box", "fdc": "FDC", "standpipe_riser": "Standpipe riser", "sprinkler_valve": "Sprinkler valve",
        "alarm_panel": "Alarm panel", "gas_shutoff": "Gas shutoff", "electric_shutoff": "Electric shutoff",
        "water_shutoff": "Water shutoff", "elevator": "Elevator", "roof_access": "Roof access", "gate_access": "Gate access",
        "hazmat_storage": "Hazmat storage", "solar_disconnect": "Solar disconnect", "stairs": "Stairs",
        "entrance": "Entrance", "electrical_room": "Electrical room", "utility_room": "Utility room",
        "standpipe_connection": "Standpipe connection", "hazard": "Hazard", "other": "Other"]

    public var name: String { label ?? Self.names[code] ?? code.replacingOccurrences(of: "_", with: " ").capitalized }
}

/// What kind of document: a photo, a floor plan and so on.
public struct SiteDocumentKind: Hashable, Sendable, Codable, Identifiable {
    public let code, name: String
    public var id: String { code }
    public init(_ code: String, name: String) { (self.code, self.name) = (code, name) }

    public static let photo = SiteDocumentKind("photo", name: "Photo")
}

/// What kind of address note: the website's categories, as the hub names them for this person.
public struct SiteNoteKind: Hashable, Sendable, Codable, Identifiable {
    public let code, name: String
    public var id: String { code }
    public init(_ code: String, name: String) { (self.code, self.name) = (code, name) }

    public var isHazard: Bool { code == "hazard" }
}

/// As the website has it.
public enum SiteNotePriority: Int, Sendable, Codable, CaseIterable {
    case high = 1, normal = 2, low = 3

    public var name: String {
        switch self {
        case .high: "High"
        case .normal: "Normal"
        case .low: "Low"
        }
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

    /// The one chosen on the map in place of this one. Still the same address a few steps away, and the same call's
    /// close by.
    public func moved(to point: Point, address: String = "") -> SitePlace {
        let away = self.point.metres(to: point)
        var new = SitePlace(point, address: address.isEmpty && away < 40 ? self.address : address)
        if away < 200 { new.call = call }
        return new
    }

}

/// One place where something added can be filed, as the hub offers it for one spot.
public struct SiteChoice: Hashable, Sendable, Codable, Identifiable {
    /// Sent back with the addition. The hub's own: never read.
    public let id: String
    public let label: String
    /// Filed by the spot alone, with no building ("Not on the map").
    public let spot: Bool
    public init(id: String, label: String, spot: Bool = false) { (self.id, self.label, self.spot) = (id, label, spot) }
}

/// What the hub took a place to be.
public struct SiteBuilding: Hashable, Sendable {
    public enum Match: String, Sendable {
        /// The place's address, or the spot is inside its outline.
        case address, inside
        /// The spot is in no outline: this is the closest, which may be the neighbour's.
        case nearest
        /// No outline there.
        case none
    }

    public var label: String
    public var match: Match
    /// The outer edge of each building of it; empty with none.
    public var outline: [[Point]]
    public var choices: [SiteChoice]
    public init(label: String = "", match: Match, outline: [[Point]] = [], choices: [SiteChoice]) {
        (self.label, self.match, self.outline, self.choices) = (label, match, outline, choices)
    }

    /// Metres from a spot to it, 0 inside; nil with no outline.
    public func metres(to spot: Point) -> Double? {
        let flat = Flat(spot)
        return outline.filter { $0.count > 2 }.map { ring in
            // (a line east from the spot crosses the edge of what it is in an odd number of times)
            let edges = zip(ring, ring.dropFirst() + [ring[0]])
            let crossings = edges.count { a, b in
                (a.latitude > spot.latitude) != (b.latitude > spot.latitude)
                    && spot.longitude < a.longitude + (spot.latitude - a.latitude) / (b.latitude - a.latitude) * (b.longitude - a.longitude)
            }
            return crossings % 2 == 1 ? 0 : flat.closest(on: ring + [ring[0]]).metres
        }.min()
    }

    /// What is taken without asking. Nil when only the person can say.
    public var obvious: SiteChoice? {
        switch match {
        case .address, .inside: choices.first { !$0.spot }
        case .none: choices.first { $0.spot }
        case .nearest: nil
        }
    }
}

/// What a page that adds something knows of the building, before Save.
public enum SiteLookup: Sendable, Equatable {
    case reading
    /// The hub couldn't be asked: saving stays possible, and it is asked before sending.
    case unchecked
    case known(SiteBuilding)

    public func allowsSave(_ choice: SiteChoice?) -> Bool {
        switch self {
        case .reading: false
        case .unchecked: true
        case .known: choice != nil
        }
    }

    public var building: SiteBuilding? { if case .known(let building) = self { building } else { nil } }
}

/// What the hub offers this person. Nil from the hub: nothing is added from this phone.
public struct SiteOffer: Hashable, Sendable, Codable {
    /// What it takes, in the order to offer it.
    public var points: [SitePointKind]
    public var documents: [SiteDocumentKind]
    /// Nil from a hub that takes no address notes, and in what an earlier version of the app kept.
    var noteKinds: [SiteNoteKind]?
    public init(points: [SitePointKind], documents: [SiteDocumentKind], notes: [SiteNoteKind]? = nil) {
        (self.points, self.documents, noteKinds) = (points, documents, notes)
    }

    /// Address note categories, hazards first.
    public var notes: [SiteNoteKind] {
        let all = noteKinds ?? []
        return all.filter(\.isHazard) + all.filter { !$0.isHazard }
    }

    /// What can be picked for a plan: every document that isn't a photo.
    public var plans: [SiteDocumentKind] { documents.filter { $0.code != SiteDocumentKind.photo.code } }
}

/// What is already recorded at a place.
public struct SiteRecord: Sendable, Equatable {
    public struct SitePoint: Sendable, Equatable, Identifiable {
        public let id: String
        public let kind: SitePointKind
        public let label, floor, note: String
        public let point: Point?
        /// Matched by place, not by the building: it may be the neighbour's.
        public let isNearby: Bool
        /// Filed under another address in the same building.
        public let atAddress: String?
        public let isReviewDue: Bool
        /// Goes up with every change; sent back with one.
        public let version: Int
        /// The hub's word that this person may change or remove it.
        public let canChange: Bool
        public init(id: String, kind: SitePointKind, label: String = "", floor: String = "", note: String = "", point: Point?, isNearby: Bool = false, isReviewDue: Bool = false,
                    version: Int = 1, canChange: Bool = false, atAddress: String? = nil) {
            (self.id, self.kind, self.label, self.floor, self.note, self.point) = (id, kind, label, floor, note, point)
            (self.isNearby, self.isReviewDue, self.version, self.canChange) = (isNearby, isReviewDue, version, canChange)
            self.atAddress = atAddress
        }
    }

    public struct Photo: Sendable, Equatable, Identifiable {
        public let id, title, floor, note: String
        public let point: Point?
        /// Degrees from true north that the camera faced; nil when nobody said.
        public let heading: Double?
        public let isNearby: Bool
        public let atAddress: String?
        public let version: Int
        public let canChange: Bool
        public init(id: String, title: String = "", floor: String = "", note: String = "", point: Point?, heading: Double? = nil, isNearby: Bool = false,
                    version: Int = 1, canChange: Bool = false, atAddress: String? = nil) {
            (self.id, self.title, self.floor, self.note, self.point, self.heading, self.isNearby) = (id, title, floor, note, point, heading, isNearby)
            (self.version, self.canChange, self.atAddress) = (version, canChange, atAddress)
        }

        /// "Rear door · Floor 1 · Faces NE".
        public var facts: String {
            [atAddress.map { "At \($0)" } ?? "", title, floor.isEmpty ? "" : "Floor \(floor)", heading.map { "Faces \(Heading.name($0))" } ?? "",
             isNearby && atAddress == nil ? "May be next door" : ""]
                .filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }

    /// Any document that isn't a photo.
    public struct Plan: Sendable, Equatable, Identifiable {
        public let id, title, floor, note: String
        public let isNearby: Bool
        public let atAddress: String?
        /// "Floor plan".
        public let kindName: String
        public let point: Point?
        public let heading: Double?
        public let version: Int
        public let canChange: Bool
        public init(id: String, title: String, floor: String = "", isNearby: Bool = false, note: String = "", kindName: String = "Plan", point: Point? = nil,
                    heading: Double? = nil, version: Int = 1, canChange: Bool = false, atAddress: String? = nil) {
            (self.id, self.title, self.floor, self.isNearby, self.note, self.kindName) = (id, title, floor, isNearby, note, kindName)
            (self.point, self.heading, self.version, self.canChange, self.atAddress) = (point, heading, version, canChange, atAddress)
        }
    }

    /// An address note: what the website shows under Address notes.
    public struct Note: Sendable, Equatable, Identifiable {
        public let id: String
        public let category: SiteNoteKind
        public let text: String
        public let priority: SiteNotePriority
        public let isReviewDue: Bool
        /// When it stops being shown; nil with no end.
        public let expires: Date?
        public let isNearby: Bool
        /// Filed under another address in the same building: after this address's own, whatever its priority.
        public let atAddress: String?
        public let version: Int
        public let canChange: Bool
        public init(id: String, category: SiteNoteKind, text: String, priority: SiteNotePriority = .normal, isReviewDue: Bool = false,
                    expires: Date? = nil, isNearby: Bool = false, version: Int = 1, canChange: Bool = false, atAddress: String? = nil) {
            (self.id, self.category, self.text, self.priority, self.isReviewDue) = (id, category, text, priority, isReviewDue)
            (self.expires, self.isNearby, self.version, self.canChange, self.atAddress) = (expires, isNearby, version, canChange, atAddress)
        }
    }

    /// The building's address as the hub has it; empty when it didn't say.
    public var address: String
    /// This address's own first; hazards first in each, then by priority.
    public var notes: [Note]
    public var points: [SitePoint]
    public var photos: [Photo]
    public var plans: [Plan]
    /// Some of it couldn't be read: what is missing here may well be recorded.
    public var isPartial: Bool
    /// Nil when it couldn't be told which building this is.
    public var building: SiteBuilding?

    public init(address: String = "", notes: [Note] = [], points: [SitePoint] = [], photos: [Photo] = [], plans: [Plan] = [], isPartial: Bool = false, building: SiteBuilding? = nil) {
        (self.address, self.points, self.photos, self.plans, self.isPartial, self.building) = (address, points, photos, plans, isPartial, building)
        self.notes = notes.enumerated().sorted {
            ($0.element.atAddress == nil ? 0 : 1, $0.element.category.isHazard ? 0 : 1, $0.element.priority.rawValue, $0.offset)
                < ($1.element.atAddress == nil ? 0 : 1, $1.element.category.isHazard ? 0 : 1, $1.element.priority.rawValue, $1.offset)
        }.map(\.element)
    }

    public var isEmpty: Bool { !isPartial && notes.isEmpty && points.isEmpty && photos.isEmpty && plans.isEmpty }
}

/// The longest the hub keeps of each, as its pre-plan points and site documents do now.
public enum SiteLimit {
    public static let title = 80, floor = 20, note = 300
    /// An address note's words.
    public static let addressNote = 500
    /// A file.
    public static let bytes = 25 * 1024 * 1024
}

/// One thing a person added, as it is kept until the hub has it.
public struct SiteItem: Sendable, Equatable, Codable, Identifiable {
    public enum What: Sendable, Equatable, Codable {
        case point(SitePointKind)
        case photo(title: String, heading: Double?)
        case plan(SiteDocumentKind, title: String)
        /// An address note; its words are the item's `note`. It has no spot and no floor.
        case note(SiteNoteKind, SiteNotePriority)
    }

    /// Made up once, when it is added: the hub knows a repeat by it, so that nothing is added twice.
    public let id: String
    public var what: What
    /// The building whose page it was added on.
    public var place: SitePlace
    /// Where on the map the person put it; nil for a plan.
    public var spot: Point?
    public var floor, note: String
    /// The building the person saw and took when saving. Nil when it couldn't be read then: settled before sending.
    public var choice: SiteChoice?
    /// The name given to a place that is not on the map.
    public var buildingName: String?
    public let added: Date
    /// Why the hub will not take it, as it stands. Kept until the person says.
    public var refusal: SiteRefusal?
    public var isRefused: Bool { refusal != nil }
    /// Who was signed in: nobody else's sign-in sends it.
    public internal(set) var owner = ""

    public init(_ what: What, at place: SitePlace, spot: Point? = nil, floor: String = "", note: String = "", id: String = UUID().uuidString.lowercased(), added: Date = .now,
                choice: SiteChoice? = nil, buildingName: String = "") {
        (self.what, self.place, self.id, self.added, self.choice) = (what, place, id, added, choice)
        self.buildingName = choice?.spot == true ? Self.clip(buildingName, SiteLimit.title) : nil
        self.spot = spot
        let limit = if case .note = what { SiteLimit.addressNote } else { SiteLimit.note }
        (self.floor, self.note) = (Self.clip(floor, SiteLimit.floor), Self.clip(note, limit))
        switch what {
        case .note: self.spot = nil
        case .photo(let title, let heading):
            self.what = .photo(title: Self.clip(title, SiteLimit.title), heading: heading.map(Heading.normal))
            self.spot = spot ?? place.point
        case .plan(let kind, let title): self.what = .plan(kind, title: Self.clip(title, SiteLimit.title))
        case .point: self.spot = spot ?? place.point
        }
    }

    private static func clip(_ text: String, _ length: Int) -> String { String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(length)) }

    /// "Gas shutoff", "Photo: Rear door".
    public var name: String {
        switch what {
        case .point(let kind): kind.name
        case .photo(let title, _): title.isEmpty ? "Photo" : "Photo: \(title)"
        case .plan(let kind, let title): title.isEmpty ? kind.name : "\(kind.name): \(title)"
        case .note(let kind, _): "\(kind.name) note"
        }
    }

    /// The hub wants a title on every document: the kind's name where the person gave none. It has no field for the
    /// name of a place that is not on the map, so that goes in front.
    public var sentTitle: String {
        let own = switch what {
        case .point, .note: ""
        case .photo(let title, _): title.isEmpty ? SiteDocumentKind.photo.name : title
        case .plan(let kind, let title): title.isEmpty ? kind.name : title
        }
        guard let name = buildingName, !name.isEmpty, !own.isEmpty else { return own }
        return Self.clip("\(name): \(own)", SiteLimit.title)
    }
}

/// Who is signed in, as the hub has them, and what they may add.
public struct SiteMe: Sendable, Equatable {
    /// The person, the same on whatever phone and after any new sign-in: what was added belongs to them.
    public let person: String
    /// Nil when they may not add.
    public let offer: SiteOffer?
    public init(person: String, offer: SiteOffer?) { (self.person, self.offer) = (person, offer) }
}

/// What a person has begun and not saved. Kept on the phone as it changes: the app can be ended at any time, and often
/// is while the camera is open.
public struct SiteDraft: Sendable, Equatable, Codable, Identifiable {
    public enum Sort: String, Sendable, Codable, CaseIterable { case note, point, photo, plan }

    /// Becomes the item's id, so that one saved as the app ends is not saved twice. A result that took a while (a picture
    /// from the library) goes to this draft or nowhere.
    public let id: String
    public let sort: Sort
    /// What the building is read for, here and when it is sent.
    public internal(set) var place: SitePlace
    public var spot: Point
    public var kind: SitePointKind?
    public var document: SiteDocumentKind?
    public var heading: Double?
    /// An address note's category and priority; its words are `note`.
    public var noteKind: SiteNoteKind?
    public var priority: SiteNotePriority?
    public var title = "", floor = "", note = ""
    /// The building it will be filed under, once one was taken.
    public var choice: SiteChoice?
    public var buildingName: String?
    /// Its picture or PDF is on the phone.
    public internal(set) var hasFile = false
    /// It had one once: still the person's unfinished work while it is being taken again.
    public internal(set) var hadFile: Bool?
    /// Its PDF was picked from Files, as it is: it goes with whatever is inside it.
    public var isFromFiles: Bool?
    public internal(set) var owner = ""

    public init(_ sort: Sort, at place: SitePlace, id: String = UUID().uuidString.lowercased()) {
        (self.sort, self.place, self.spot, self.id) = (sort, place, place.point, id)
    }

    /// Something of the person's is in it: one that is only opened is not worth keeping.
    public var isBegun: Bool {
        switch sort {
        case .note: !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .point: kind != nil
        case .photo, .plan: hasFile || hadFile == true
        }
    }

    /// Put on the map by a pin.
    private var hasPin: Bool { sort == .point || sort == .photo }

    /// The hub takes no pin over a kilometre from the place it was read for: the building is then read for the pin.
    public var isBeyondReach: Bool { hasPin && place.point.metres(to: spot) > 900 }

    /// The pin was moved well off what this is filed under: what is under the pin is worth reading.
    public func isOff(_ building: SiteBuilding) -> Bool {
        let moved = place.point.metres(to: spot)
        guard hasPin, let choice, moved > 5 else { return false }
        return (choice.spot ? nil : building.metres(to: spot)) ?? moved > 30
    }

    /// From a reading at the pin: a building it is inside that isn't the one taken. One merely nearest isn't offered: a
    /// photo is often taken from the street.
    public func otherBuilding(at pin: SiteBuilding) -> SiteChoice? {
        guard pin.match == .inside, let one = pin.obvious, one.id != choice?.id else { return nil }
        return one
    }
}

/// What the app needs of the hub for this.
public protocol SiteHub: Sendable {
    /// Throws `notServed` when this hub doesn't offer it at all.
    func me() async throws(HubFailure) -> SiteMe
    func record(at place: SitePlace) async throws(HubFailure) -> SiteRecord
    /// A recorded photo's picture.
    func picture(_ photo: String) async throws(HubFailure) -> Data
    /// A recorded plan, as a PDF or a picture.
    func document(_ plan: String) async throws(HubFailure) -> Data
    /// Sent again with the same `item.id` until answered: it must be taken once. `file`: a photo's JPEG or a plan's PDF.
    /// Throws when it can't be told whether the hub has it: `unreachable` only when there is no way to the hub at all,
    /// `busy` for one that was cut off or took too long.
    func send(_ item: SiteItem, file: Data?) async throws(HubFailure) -> SiteAnswer
    /// Asked once, now, never kept for later. Throws as `send` does.
    func change(_ target: SiteTarget, _ change: SiteChange) async throws(HubFailure) -> SiteChangeAnswer
    func remove(_ target: SiteTarget, version: Int) async throws(HubFailure) -> SiteChangeAnswer
}

public enum SiteAnswer: Sendable {
    case taken
    /// It won't take this one as it stands.
    case refused(SiteRefusal)
    /// Too many for now, as the day's limit of uploads: not before this long, and not lost.
    case later(seconds: Double)
}

public enum SiteRefusal: String, Codable, Sendable {
    /// The building has as many as the hub keeps.
    case full
    /// Not a picture or PDF it can read, or too big.
    case badFile
    /// This person may not add it.
    case notAllowed
    /// The person has to say which building: it couldn't be told, or what they took is no longer offered.
    case building
    /// The pin is further from the building than the hub takes.
    case tooFar
    case other

    public var words: String {
        switch self {
        case .full: "This building can't hold any more. An admin can remove some."
        case .badFile: "The file couldn't be used."
        case .notAllowed: "You may not add this. Ask a Sizeup admin."
        case .building: "Not sent yet: say which building it belongs to."
        case .tooFar: "The pin is too far from the building. Move it closer."
        case .other: "Not accepted."
        }
    }
}
