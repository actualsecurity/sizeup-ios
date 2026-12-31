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
    /// Its status was worked out, not said (the hub's `unconfirmed`): never shown as a firm one.
    public var isUnconfirmed = false

    /// The status as it is said on a call: "Responding · not confirmed".
    public var said: String { Self.said(StatusWords.shown(status), isUnconfirmed: isUnconfirmed) }
    public var spoken: String { Self.said(StatusWords.spoken(status), isUnconfirmed: isUnconfirmed) }
    private static func said(_ status: String, isUnconfirmed: Bool) -> String { isUnconfirmed ? "\(status) · not confirmed" : status }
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
    /// Filed under another address in the same building: said on it, listed after this address's own, never critical.
    public let atAddress: String?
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

/// A 60 Control page that went out for the call.
public struct CallPage: Hashable, Sendable, Identifiable {
    public let at: Date
    /// The kind of call the page said; empty when none was made out.
    public let kind: String
    public let channel: String
    /// As speech-to-text heard them; empty when there are none.
    public let words: String
    /// It may be this call, and no person has said so.
    public let isUnconfirmed: Bool
    /// An unconfirmed page's own call, when it has one.
    public let other: SizeUp.ID?
    /// The same transmission among the radio lines: its recording is offered here, and it isn't listed again there.
    public internal(set) var recording: RadioLine?

    public var id: String { "\(at.timeIntervalSince1970) \(channel) \(other ?? "")" }
    /// Said after the time.
    public var about: String { [kind, channel].filter { !$0.isEmpty }.joined(separator: " · ") }
}

extension [CallPage] {
    /// More than this are folded to the first: "1 more" would take nearly the room the page does.
    private static var unfolded: Int { 2 }
    public var isFoldable: Bool { count > Self.unfolded }

    /// Folded, the first page, and the one whose recording is on: it can't be paused out of sight.
    public func shown(isAll: Bool, playing: RadioLine.ID?) -> [CallPage] {
        guard isFoldable, !isAll else { return self }
        return enumerated().filter { $0.offset == 0 || playing != nil && $0.element.recording?.id == playing }.map(\.element)
    }
}

extension [RadioLine] {
    /// Those not already there as a page.
    public func besides(_ pages: [CallPage]) -> [RadioLine] {
        let paged = Set(pages.compactMap(\.recording?.id))
        return filter { !paged.contains($0.id) }
    }
}

/// What a notice that is up is about, and until when. The hub's words, to show: never branched on.
public struct Standing: Hashable, Sendable {
    public enum End: Equatable, Sendable {
        /// No end time was given.
        case open
        case left(until: Date, minutes: Int)
        /// Past its end, and still up.
        case due(Date)
    }

    /// "Alarm offline until 18:00".
    public let title: String
    public let until: Date?

    public func end(now: Date) -> End {
        guard let until else { return .open }
        // (the minute that has started is still left: never "0 min left" before the time)
        return now < until ? .left(until: until, minutes: Int((until.timeIntervalSince(now) / 60).rounded(.up))) : .due(until)
    }
}

/// A notice that is up where a call is: at its building, on its street, or on a rig's way to it.
public struct PlaceNotice: Hashable, Sendable, Identifiable {
    /// The notice's own event.
    public let id: String
    public let standing: Standing
    /// Where on the street; nil at the same building, and when it isn't known. Not repeated in the title.
    public var place: String? = nil
    /// It is on a rig's way to the call, not at it.
    public var isOnWay = false

    /// The line under the title: where it is, and that it is on the way, so it isn't taken for one at the scene.
    public var placeLine: String? {
        guard isOnWay else { return place }
        return place.map { String(localized: "On the way · \($0)") } ?? String(localized: "On the way")
    }
}

/// A street notice on the likely way of some rigs to a call: only for a person on one of them.
public struct RouteNotice: Hashable, Sendable {
    public let notice: PlaceNotice
    /// Board codes, "E99".
    public let units: Set<String>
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
    /// What it is about and until when, on a notice that says so. Nil from an older hub.
    public let standing: Standing?
    /// The notices up at this call's building, and on its street.
    public internal(set) var placeNotices: [PlaceNotice]
    /// The street notices on the way there, each with its rigs: shown by `notices(onRig:)`.
    public internal(set) var routeNotices: [RouteNotice]
    /// Who has acknowledged this notice, the earliest first.
    public let acknowledged: [Acknowledgement]
    public let kind, detail: String
    public let address, crossStreets, place: String
    /// The address alone: no apartment, and nothing typed beside it.
    public let street: String
    public let point: Point?
    public let remarks: String
    public internal(set) var created: Date
    /// The hub's clock when it answered: "how old is this" must not depend on the phone's clock.
    public let asOf: Date
    public let units: [UnitOnCall]
    public let facts: [Topic: [Fact]]
    /// Newest first.
    public let radio: [RadioLine]
    /// Oldest first. Empty also when the hub doesn't say: either way there is nothing to show.
    public let pages: [CallPage]

    /// There is a building to know about: a house number, or a named place. A closed road or a crossing has neither.
    public var hasBuilding: Bool { !place.isEmpty || street.prefixMatch(of: /\d+[A-Za-z]?(-\d+[A-Za-z]?)?\s/) != nil }

    /// Every high-priority fact, hazards first: what the screen shows before anything has to be opened.
    public var critical: [Fact] {
        Topic.allCases.flatMap { facts[$0, default: []].filter(\.isHighPriority) }
    }
}

/// One member has seen a notice. It says nothing of coming.
public struct Acknowledgement: Sendable, Hashable, Identifiable {
    public let person, name: String
    public let member: Member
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
        self.init(call, asOf: asOf, facts: [:], radio: [], pages: [], names: names)
    }

    init(_ call: Components.Schemas.Incident, asOf: Double, facts: [Topic: [Fact]], radio: [RadioLine], pages: [CallPage], names: Names) {
        id = call.id
        number = call.number
        isEmergency = call.emergency
        isNotice = call.notice == true && !call.emergency
        acknowledged = (call.acknowledged ?? []).map {
            Acknowledgement(person: $0.person.id, name: $0.person.name.isEmpty ? $0.person.callsign : $0.person.name, member: Member($0.person), at: Date(timeIntervalSince1970: $0.at))
        }
        let isOpen = !["closed", "dismissed"].contains(call.status)
        self.isOpen = isOpen
        let isNotice = call.notice == true && !call.emergency
        standing = isNotice ? (call.noticeInfo?.value1).map { Standing(title: $0.title, until: $0.untilAt.map(Date.init(timeIntervalSince1970:))) } : nil
        // (each notice is read by itself, and one that can't be is left out: Lenient.swift)
        let isShown = isOpen && !isNotice
        placeNotices = isShown ? (call.placeNotices ?? []).compactMap { $0.read().map { PlaceNotice($0) } } : []
        routeNotices = isShown ? (call.routeNotices ?? []).compactMap { $0.read().map { RouteNotice($0) } } : []
        isOurs = ["CAD feed", "60 Control page"].contains(call.source) || call.emergency
        kind = names.type(call._type, call.typeName)
        detail = call.subtype.isEmpty ? "" : names.subtype(call.subtype, call.subtypeName)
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
        self.pages = pages
    }

    private static func facts(notes: [Components.Schemas.PremiseNote], points: [Components.Schemas.PreplanPoint], address: String) -> [Topic: [Fact]] {
        func isThisAddress(_ label: String) -> Bool { label.caseInsensitiveCompare(address) == .orderedSame }

        // Notes come first in each topic: the hub already ranks them for this type of call.
        var facts: [Topic: [Fact]] = [:]
        for note in notes {
            facts[Topic(note: note.category), default: []].append(Fact(
                id: "note-\(note.id)", kind: note.category, title: Fact.title(note: note.category), text: note.text,
                isHighPriority: note.priority == 1 && note.atAddress == nil, nearby: note.atAddress == nil && note.nearby && !isThisAddress(note.label) ? note.label : nil, isReviewDue: note.reviewDue,
                floor: nil, point: nil, atAddress: note.atAddress))
        }
        for item in points {
            let name = Fact.title(point: item.kind)
            facts[Topic(point: item.kind), default: []].append(Fact(
                id: "point-\(item.id)", kind: item.kind, title: name,
                text: [item.label == name ? "" : item.label, item.note].filter { !$0.isEmpty }.joined(separator: ". "),
                isHighPriority: item.priority == 1 && item.atAddress == nil, nearby: item.atAddress == nil && item.nearby ? "" : nil, isReviewDue: item.reviewDue,
                floor: item.level, point: Point(item.lat, item.lon), atAddress: item.atAddress))
        }
        return facts.mapValues { all in all.filter { $0.atAddress == nil } + all.filter { $0.atAddress != nil } }
    }

    /// A looked-up place, for the parts of a call's screen that show what is known there. No call: no type, units or time.
    init(at place: FoundPlace, notes: [Components.Schemas.PremiseNote], points: [Components.Schemas.PreplanPoint],
         notices: [Components.Schemas.PlaceNotice] = [], asOf: Double) {
        let address = place.detail.isEmpty ? place.label : place.detail
        (id, number, isEmergency, isOpen, kind, detail) = ("place", nil, false, false, "", "")
        (self.address, street, crossStreets, self.place, point) = (place.label, address, place.whereabouts, "", place.point)
        (remarks, created, self.asOf, units, radio) = ("", Date(timeIntervalSince1970: asOf), Date(timeIntervalSince1970: asOf), [], [])
        (isNotice, acknowledged, isOurs, pages) = (false, [], false, [])
        (standing, placeNotices, routeNotices) = (nil, notices.map { PlaceNotice($0) }, [])
        facts = Self.facts(notes: notes, points: points, address: address)
    }

    public init(_ answer: Components.Schemas.IncidentDetail, names: Names = .bundled) {
        let more = answer.value2
        let address = answer.value1.address
        let facts = Self.facts(notes: more.premise, points: more.preplan, address: address)
        // (a transmission not transcribed yet, or with no words in it, says nothing to a reader)
        let radio = more.radio.filter { !$0.text.isEmpty || $0.emergency }.map { RadioLine($0) }
        var pages = (more.pages ?? []).map {
            // (a page has only the code: of the call's own type, the call's name for it serves)
            CallPage(at: Date(timeIntervalSince1970: $0.at), kind: $0._type.isEmpty ? "" : names.type($0._type, $0._type == answer.value1._type ? answer.value1.typeName : nil), channel: $0.channel, words: $0.text,
                     isUnconfirmed: $0.nested, other: $0.nested ? $0.incidentId : nil)
        }.sorted { $0.at < $1.at }
        // (a page is in the radio log too: the same moment on the same channel. A priority message stays among the lines.)
        for index in pages.indices {
            pages[index].recording = radio.first { $0.at == pages[index].at && $0.channel == pages[index].channel && !$0.isEmergency }
        }
        self.init(answer.value1, asOf: more.serverTime, facts: facts, radio: radio.sorted { $0.at > $1.at }, pages: pages, names: names)
    }
}

extension SizeUp {
    /// The notices to show on this call to somebody on `rig`, each once: those here, then those on that rig's way.
    /// With no rig, only those here.
    public func notices(onRig rig: String?) -> [PlaceNotice] {
        var seen: Set<String> = []
        let onWay = rig.map { rig in routeNotices.filter { $0.units.contains(rig) }.map(\.notice) } ?? []
        return (placeNotices + onWay).filter { seen.insert($0.id).inserted }
    }
}

extension PlaceNotice {
    init(_ notice: Components.Schemas.PlaceNotice) {
        self.init(id: notice.incidentId, title: notice.title, untilAt: notice.untilAt, place: notice.place)
    }

    /// The hub ends a street notice's title with where it is, which has a line of its own here.
    init(id: String, title: String, untilAt: Double?, place: String?) {
        let place = place.flatMap { $0.isEmpty ? nil : $0 }
        var title = title
        if let place, title.hasSuffix(", \(place)") { title.removeLast(place.count + 2) }
        self.init(id: id, standing: Standing(title: title, until: untilAt.map(Date.init(timeIntervalSince1970:))), place: place)
    }
}

extension RouteNotice {
    init(_ notice: Components.Schemas.RouteNotice) {
        var line = PlaceNotice(id: notice.incidentId, title: notice.title, untilAt: notice.untilAt, place: notice.place)
        line.isOnWay = true
        self.init(notice: line, units: Set(notice.units))
    }
}

extension UnitOnCall {
    init(_ unit: Components.Schemas.Assignment, names: Names) {
        id = unit.unitId
        isAssumed = unit.assumed ?? false
        name = unit.name
        status = names.status(unit.status, unit.statusName)
        // The time it cleared this call decides, whatever its status says now: it may already be on another one.
        progress = unit.clearedAt != nil ? .clear : Names.progress(role: names.role(unit.status, unit.statusRole))
        let time: Double? = switch progress {
        case .clear: unit.clearedAt
        case .onScene: unit.onsceneAt
        case .responding: unit.enrouteAt
        case .dispatched: unit.dispatchedAt
        case .other: nil
        }
        since = time.map(Date.init(timeIntervalSince1970:))
        // (a unit that has cleared is past being asked about)
        isUnconfirmed = progress != .clear && unit.unconfirmed ?? false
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
        case "hazard", "hazmat_storage": .hazards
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
        case "other", "": "Site note"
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
