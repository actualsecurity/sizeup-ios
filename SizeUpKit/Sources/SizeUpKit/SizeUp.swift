import Foundation
import SizeUpAPI

public struct Point: Hashable, Sendable, Codable {
    public let latitude, longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    init?(_ latitude: Double?, _ longitude: Double?) {
        guard let latitude, let longitude else { return nil }
        self.init(latitude: latitude, longitude: longitude)
    }
}

public struct UnitOnCall: Hashable, Sendable, Identifiable {
    /// How far along a unit is, first in first: the order the screen lists them.
    public enum Progress: Int, Sendable, Comparable {
        case onScene, responding, dispatched, other, clear
        public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    public let id, name, status: String
    public let progress: Progress
    /// When it reached that point, if the hub knows.
    public let since: Date?
    /// On the call only by the full department rule, and nothing says it went: shown lighter.
    public let isAssumed: Bool
}

/// One thing known about the building: an address note or a pre-plan point.
public struct Fact: Hashable, Sendable, Identifiable {
    public let id: String
    /// The hub's code for it ("knox_box", "hazard").
    public let kind: String
    public let title, text: String
    public let isHighPriority: Bool
    /// Found by where it is on the map, not by the call's address: it may be this building's or the one beside it.
    /// Says whose the hub thinks it is, when it knows; nil when it is this address's own.
    public let nearby: String?
    /// Past its review date: say so, never hide it.
    public let isReviewDue: Bool
    public let floor: String?
    public let point: Point?
}

/// Something said on the radio about the call, as speech-to-text heard it.
public struct RadioLine: Hashable, Sendable, Identifiable {
    public let id: String
    public let at: Date
    public let channel: String
    /// The talker as the console labels it; empty when not known.
    public let who: String
    public let words: String
    public let isEmergency: Bool
    /// There is a recording of it.
    public let hasAudio: Bool
}

/// What a responder needs before getting on scene, in the order it is needed.
///
/// Nothing the hub sent is ever left out: a category or kind this version of the app doesn't know lands in `.other`.
public struct SizeUp: Sendable, Identifiable {
    public enum Topic: Int, CaseIterable, Sendable {
        case hazards, access, protection, shutoffs, occupants, other
    }

    public let id: String
    public let number: String?
    public let isEmergency, isOpen: Bool
    /// One of ours, as the phones' alerts have it (sizeup/push/sources.py): the county feed's, a page's, or an emergency.
    public let isOurs: Bool
    /// Of a type nobody responds to (a test, a notification), by the hub's say: listed apart. Never an emergency.
    public let isNotice: Bool
    /// Who has acknowledged this notice, the earliest first.
    public let acknowledged: [Acknowledgement]
    public let kind, detail: String
    public let address, crossStreets, place: String
    /// The address alone: no apartment, and nothing typed beside it.
    public let street: String
    public let point: Point?
    public let remarks: String
    public let created: Date
    /// The hub's clock when it answered: "how old is this" must not depend on the phone's clock.
    public let asOf: Date
    public let units: [UnitOnCall]
    public let facts: [Topic: [Fact]]
    /// Newest first.
    public let radio: [RadioLine]

    /// Every high-priority fact, hazards first: what the screen shows before anything has to be opened.
    public var critical: [Fact] {
        Topic.allCases.flatMap { facts[$0, default: []].filter(\.isHighPriority) }
    }
}

/// One member has seen a notice. It says nothing of coming.
public struct Acknowledgement: Sendable, Hashable, Identifiable {
    public let person, name: String
    public let at: Date
    public var id: String { person }
}

extension [SizeUp] {
    /// Those the list of calls has, and the number on it counts.
    public var calls: [SizeUp] { filter { !$0.isNotice } }
    public var notices: [SizeUp] { filter(\.isNotice) }
}

extension SizeUp {
    /// A call as a list shows it: everything but what is known about its building.
    public init(_ call: Components.Schemas.Incident, asOf: Double, names: Names = .bundled) {
        self.init(call, asOf: asOf, facts: [:], radio: [], names: names)
    }

    init(_ call: Components.Schemas.Incident, asOf: Double, facts: [Topic: [Fact]], radio: [RadioLine], names: Names) {
        id = call.id
        number = call.number
        isEmergency = call.emergency
        isNotice = call.notice == true && !call.emergency
        acknowledged = (call.acknowledged ?? []).map {
            Acknowledgement(person: $0.person.id, name: $0.person.name.isEmpty ? $0.person.callsign : $0.person.name, at: Date(timeIntervalSince1970: $0.at))
        }
        isOpen = !["closed", "dismissed"].contains(call.status)
        isOurs = ["CAD feed", "60 Control page"].contains(call.source) || call.emergency
        kind = names.type(call._type)
        detail = call.subtype.isEmpty ? "" : names.subtype(call.subtype)
        address = [call.address, call.unit].filter { !$0.isEmpty }.joined(separator: ", ")
        street = call.address
        crossStreets = call.crossStreet
        place = call.place
        point = Point(call.lat, call.lon)
        remarks = call.remarks
        created = Date(timeIntervalSince1970: call.createdAt)
        self.asOf = Date(timeIntervalSince1970: asOf)
        units = call.units.map { UnitOnCall($0, names: names) }
            .sorted { ($0.progress, $0.since ?? .distantFuture, $0.name) < ($1.progress, $1.since ?? .distantFuture, $1.name) }
        self.facts = facts
        self.radio = radio
    }

    private static func facts(notes: [Components.Schemas.PremiseNote], points: [Components.Schemas.PreplanPoint], address: String) -> [Topic: [Fact]] {
        func isThisAddress(_ label: String) -> Bool { label.caseInsensitiveCompare(address) == .orderedSame }

        // Notes come first in each topic: the hub already ranks them for this type of call.
        var facts: [Topic: [Fact]] = [:]
        for note in notes {
            facts[Topic(note: note.category), default: []].append(Fact(
                id: "note-\(note.id)", kind: note.category, title: Fact.title(note: note.category), text: note.text,
                isHighPriority: note.priority == 1, nearby: note.nearby && !isThisAddress(note.label) ? note.label : nil, isReviewDue: note.reviewDue,
                floor: nil, point: nil))
        }
        for item in points {
            let name = Fact.title(point: item.kind)
            facts[Topic(point: item.kind), default: []].append(Fact(
                id: "point-\(item.id)", kind: item.kind, title: name,
                text: [item.label == name ? "" : item.label, item.note].filter { !$0.isEmpty }.joined(separator: ". "),
                isHighPriority: item.priority == 1, nearby: item.nearby ? "" : nil, isReviewDue: item.reviewDue,
                floor: item.level, point: Point(item.lat, item.lon)))
        }
        return facts
    }

    /// A looked-up place, for the parts of a call's screen that show what is known there. No call: no type, units or time.
    init(at place: FoundPlace, notes: [Components.Schemas.PremiseNote], points: [Components.Schemas.PreplanPoint], asOf: Double) {
        let address = place.detail.isEmpty ? place.label : place.detail
        (id, number, isEmergency, isOpen, kind, detail) = ("place", nil, false, false, "", "")
        (self.address, street, crossStreets, self.place, point) = (place.label, address, place.whereabouts, "", place.point)
        (remarks, created, self.asOf, units, radio) = ("", Date(timeIntervalSince1970: asOf), Date(timeIntervalSince1970: asOf), [], [])
        (isNotice, acknowledged, isOurs) = (false, [], false)
        facts = Self.facts(notes: notes, points: points, address: address)
    }

    public init(_ answer: Components.Schemas.IncidentDetail, names: Names = .bundled) {
        let more = answer.value2
        let address = answer.value1.address
        let facts = Self.facts(notes: more.premise, points: more.preplan, address: address)
        // (a transmission not transcribed yet, or with no words in it, says nothing to a reader)
        let radio = more.radio.filter { !$0.text.isEmpty || $0.emergency }.map {
            RadioLine(id: $0.id, at: Date(timeIntervalSince1970: $0.at), channel: $0.channel, who: $0.unit, words: $0.text, isEmergency: $0.emergency, hasAudio: $0.hasAudio)
        }
        self.init(answer.value1, asOf: more.serverTime, facts: facts, radio: radio.sorted { $0.at > $1.at }, names: names)
    }
}

extension UnitOnCall {
    init(_ unit: Components.Schemas.Assignment, names: Names) {
        id = unit.unitId
        isAssumed = unit.assumed ?? false
        name = unit.name
        status = names.status(unit.status)
        // The time it cleared this call decides, whatever its status says now: it may already be on another one.
        progress = unit.clearedAt != nil ? .clear : names.progress(unit.status)
        let time: Double? = switch progress {
        case .clear: unit.clearedAt
        case .onScene: unit.onsceneAt
        case .responding: unit.enrouteAt
        case .dispatched: unit.dispatchedAt
        case .other: nil
        }
        since = time.map(Date.init(timeIntervalSince1970:))
    }
}

extension SizeUp.Topic {
    init(note category: String) {
        self = switch category {
        case "hazard", "hoarding": .hazards
        case "access": .access
        case "medical", "animals": .occupants
        default: .other
        }
    }

    init(point kind: String) {
        self = switch kind {
        case "hazmat_storage": .hazards
        case "knox_box", "gate_access", "roof_access", "elevator": .access
        case "fdc", "standpipe_riser", "sprinkler_valve", "alarm_panel": .protection
        case "gas_shutoff", "electric_shutoff", "water_shutoff", "solar_disconnect": .shutoffs
        default: .other
        }
    }
}

extension Fact {
    static func title(note category: String) -> String {
        switch category {
        case "hazard": "Hazard"
        case "hoarding": "Hoarding"
        case "access": "Access"
        case "medical": "Medical"
        case "animals": "Animals"
        case "other", "": "Note"
        default: readable(category)
        }
    }

    static func title(point kind: String) -> String {
        switch kind {
        case "fdc": "FDC"
        case "other", "": "Pre-plan"
        default: readable(kind)
        }
    }

    private static func readable(_ code: String) -> String {
        let words = code.replacingOccurrences(of: "_", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }
}
