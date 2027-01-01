import Foundation
import SizeUpAPI

/// One part of what the hub knows around a call. "There is none", "we don't know" and "it couldn't be read" are three
/// different things to a crew, so they are three different answers here.
public enum Known<Value: Sendable>: Sendable {
    /// Looked. An empty value is a fact.
    case known(Value)
    /// The hub has no data for this place.
    case notKnown
    /// Couldn't be read this time: ask again.
    case unread
}

extension Known: Equatable where Value: Equatable {}

extension Known {
    /// A part the hub sent, or why it is missing.
    init<Part>(_ part: Part?, _ name: String, failed: [String], _ read: (Part) -> Value) {
        self = if let part { .known(read(part)) } else if failed.contains(name) { .unread } else { .notKnown }
    }

    /// This answer, or the last good one when this part couldn't be read.
    func keeping(_ last: Known) -> Known { if case .unread = self { last } else { self } }
}

/// What the hub knows around a call that changes rarely.
public struct Surroundings: Hashable, Sendable {
    public let water: Known<Water>
    public let building: Known<Building>
    public let history: Known<History>
    /// Weather, road closures, rail and highways. `notKnown` from a hub that doesn't send them.
    public var outside: Known<Outside> = .notKnown
    /// The building's site documents. `notKnown` also when the hub hands none out: nothing is said of them then.
    public var documents: Known<[SiteDocument]> = .notKnown
    /// The outlines of the building(s) the call is at, by the hub's own word: the map lights these and never another.
    /// Empty: not sure. Nil: the hub doesn't know, or sends no outlines.
    public var buildings: [String]?
    /// The hub's clock when it answered for the hydrants; nil until it has. One may have been put out of service since.
    public let waterAsOf: Date?

    /// Nothing could be read.
    public static let unread = Surroundings(water: .unread, building: .unread, history: .unread, outside: .unread, documents: .unread, waterAsOf: nil)

    /// Whether every part was answered.
    public var isWhole: Bool { water != .unread && building != .unread && history != .unread && outside != .unread && documents != .unread }

    /// This answer, with the last good one in place of what couldn't be read this time.
    public func keeping(_ last: Surroundings?) -> Surroundings {
        guard let last else { return self }
        var next = Surroundings(
            water: water.keeping(last.water), building: building.keeping(last.building), history: history.keeping(last.history),
            outside: outside.keeping(last.outside), documents: documents.keeping(last.documents), waterAsOf: waterAsOf ?? last.waterAsOf)
        next.buildings = buildings ?? last.buildings
        return next
    }
}

/// The county's records of the building. Dated, and never survey-accurate: each date belongs beside what it dates.
public struct Building: Hashable, Sendable {
    /// The call's map point is inside it. If not, it is only the nearest building, and may not be the one that called.
    public let isAtCall: Bool
    public let heightFeet: Int?
    /// As the county words it; empty when not known, as `recordAsOf`.
    public let heightAsOf: String
    public let yearBuilt: Int?
    /// Of the whole tax lot, over every building on it.
    public let lotLivingSquareFeet: Int?
    /// "Two family". nil when not known.
    public let use: String?
    /// Empty when not known, as the next two.
    public let style: String
    public let heat, fuel: String
    public let recordAsOf: String
    /// What the department recorded on its own building: empty, nil and empty when it hasn't.
    public let name: String
    public let floors: Int?
    public let notes: String

    /// The nearest building only, which may not be the one that called. One the department knows is this address's.
    public var mayBeAnother: Bool { !isAtCall && name.isEmpty && floors == nil && notes.isEmpty }

    /// Whether the tax roll says anything about it.
    public var hasRecord: Bool {
        yearBuilt != nil || lotLivingSquareFeet != nil || use != nil || !(style + heat + fuel).isEmpty
    }
}

public struct PastCall: Hashable, Sendable, Identifiable {
    public let id: String
    public let kind, detail: String
    public let created: Date
    /// How it was closed; empty when that isn't recorded.
    public let outcome: String
    public let isOpen: Bool
    public let units: [String]
}

/// The department's earlier calls at the building.
public struct History: Hashable, Sendable {
    public struct Count: Hashable, Sendable {
        public let kind: String
        public let calls: Int
    }

    public let total: Int
    /// The last few, newest first.
    public let recent: [PastCall]
    public let pastYear, pastYearFalseAlarms: Int
    /// Most frequent first.
    public let pastYearByKind: [Count]
}

extension Known: Hashable where Value: Hashable {}

extension Surroundings {
    init(_ answer: Components.Schemas.SizeUp, names: Names = .bundled) {
        self.init(hydrants: answer.hydrants, building: answer.building, history: answer.history, failed: answer.failed,
                  serverTime: answer.serverTime, names: names)
        outside = Known(answer.around, "around", failed: answer.failed) { Outside($0) }
        documents = Known(answer.documents, "documents", failed: answer.failed) { SiteDocument.listed($0) }
        buildings = answer.outlineIds
    }

    /// The parts a call's size-up and a looked-up place's share.
    init(hydrants: Components.Schemas.AroundHydrants?, building: Components.Schemas.AroundBuilding?,
         history: Components.Schemas.AroundHistory?, failed: [String], serverTime: Double, names: Names) {
        water = Known(hydrants: hydrants, failed: failed)
        waterAsOf = water == .unread ? nil : Date(timeIntervalSince1970: serverTime)
        self.building = Known(building, "building", failed: failed) { building in
            Building(
                isAtCall: building.atPoint, heightFeet: building.heightFt.map { Int($0.rounded()) }, heightAsOf: building.heightAsOf,
                yearBuilt: building.yearBuilt, lotLivingSquareFeet: building.livingAreaSqft,
                use: building.useCode.isEmpty ? nil : PropertyClass.name(building.useCode),
                style: building.style, heat: building.heat, fuel: building.fuel, recordAsOf: building.recordAsOf,
                name: building.name ?? "", floors: building.floors, notes: building.notes ?? "")
        }
        self.history = Known(history, "history", failed: failed) { history in
            History(
                total: history.total,
                recent: history.recent.map { call in
                    PastCall(
                        id: call.incidentId, kind: names.type(call._type, call.typeName), detail: call.subtype.isEmpty ? "" : names.subtype(call.subtype, call.subtypeName),
                        created: Date(timeIntervalSince1970: call.createdAt),
                        outcome: call.disposition.isEmpty ? "" : names.disposition(call.disposition, call.dispositionName),
                        isOpen: !["closed", "dismissed"].contains(call.status), units: call.units)
                },
                pastYear: history.pastYear.total, pastYearFalseAlarms: history.pastYear.falseAlarms,
                pastYearByKind: history.pastYear.byType.map { .init(kind: names.type($0._type, $0.typeName), calls: $0.total) })
        }
    }
}
