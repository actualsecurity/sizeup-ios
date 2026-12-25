import Foundation
import SizeUpAPI

/// A member, as the others see them.
public struct Member: Hashable, Sendable, Identifiable {
    public let id, name, callsign: String

    init(_ person: Components.Schemas.Person) {
        id = person.id
        name = person.name.isEmpty ? "Name not set" : person.name
        callsign = person.callsign
    }
}

/// What one member said for a call.
public struct Answer: Hashable, Sendable, Identifiable {
    public enum Place: String, Sendable { case station, scene }

    public let member: Member
    /// Nil: a word this version of the app doesn't know.
    public let said: Statement.Answer?
    /// Where they are going, or arrived.
    public let place: Place?
    public let eta: Date?
    public let at: Date
    public var id: String { member.id }

    init(_ response: Components.Schemas.Response) {
        member = Member(response.person)
        place = response.to.flatMap(Place.init)
        eta = response.etaAt.map(Date.init(timeIntervalSince1970:))
        at = Date(timeIntervalSince1970: response.updatedAt)
        said = switch (response.status, place) {
        case ("responding", .station): .toStation
        case ("responding", .scene): .toScene
        case ("arrived", _): .arrived
        case ("not_coming", _): .notComing
        default: nil
        }
    }
}

/// Who has answered for a call. Whoever isn't here hasn't been heard from, which is not the same as not coming.
public struct Coming: Hashable, Sendable {
    /// Closed: who had answered by then.
    public let isOpen: Bool
    /// Those there first, then those on the way, then the rest; the earliest answer first.
    public let answers: [Answer]
    public var mine: Answer?
    public let asOf: Date
    /// The highest count the hub has from this phone.
    public let last: Int?

    init(_ list: Components.Schemas.ResponseList) {
        isOpen = list.open
        let order: [Statement.Answer?] = [.arrived, .toScene, .toStation, nil, .notComing]
        answers = list.items.map(Answer.init).sorted { (order.firstIndex(of: $0.said)!, $0.at) < (order.firstIndex(of: $1.said)!, $1.at) }
        mine = list.mine.map(Answer.init)
        asOf = Date(timeIntervalSince1970: list.serverTime)
        last = list.lastSeq
    }

    public func count(_ said: Statement.Answer, at place: Answer.Place?? = nil) -> Int {
        answers.count { $0.said == said && (place == nil || $0.place == place!) }
    }
}

/// The firehouse someone is on duty at. It may have left the list since.
public struct Place: Hashable, Sendable {
    public let id, name: String
    init(_ place: Components.Schemas.DutyPlace) { (id, name) = (place.id, place.name) }
}

/// The person's own duty.
public struct MyDuty: Hashable, Sendable {
    public let isOn: Bool
    public let until: Date?
    /// The firehouse they are at; nil for none.
    public let place: Place?
    let changed: Date?

    init(_ duty: Components.Schemas.Duty) {
        isOn = duty.on
        until = duty.until.map(Date.init(timeIntervalSince1970:))
        place = duty.place.map(Place.init)
        changed = duty.updatedAt.map(Date.init(timeIntervalSince1970:))
    }

    public func isOn(at time: Date) -> Bool { isOn && until.map { $0 > time } ?? true }
}

/// Who is on duty.
public struct Roster: Hashable, Sendable {
    public struct Entry: Hashable, Sendable, Identifiable {
        public let member: Member
        public let since: Date
        public let until: Date?
        public let place: Place?
        public var id: String { member.id }
    }

    private let entries: [Entry]
    /// Where one can be on duty. Empty when the hub doesn't ask.
    public let firehouses: [Firehouse]
    public var mine: MyDuty
    public let asOf: Date
    public let last: Int?

    init(_ roster: Components.Schemas.DutyRoster) {
        entries = roster.items.map { Entry(member: Member($0.person), since: Date(timeIntervalSince1970: $0.since), until: $0.until.map(Date.init(timeIntervalSince1970:)), place: $0.place.map(Place.init)) }
        firehouses = (roster.places ?? []).map(Firehouse.init)
        mine = MyDuty(roster.mine)
        asOf = Date(timeIntervalSince1970: roster.serverTime)
        last = roster.lastSeq
    }

    /// Without those whose time has run out since the hub was asked.
    public func onDuty(at time: Date) -> [Entry] { entries.filter { $0.until.map { $0 > time } ?? true } }
}

extension Outbox {
    /// What the hub's lists have of the person's own. Not for a list asked for before the last change was taken.
    public mutating func saw(_ list: Coming, for call: String) -> Bool {
        // (closed: it stands as it was then)
        list.isOpen && saw(.call(call), at: list.mine?.at, last: list.last)
    }

    public mutating func saw(_ roster: Roster) -> Bool { saw(.duty, at: roster.mine.changed, last: roster.last) }
}

extension Components.Schemas.ResponseWrite {
    init(_ answer: Statement.Answer, seq: Int, age: TimeInterval) {
        let (status, to): (StatusPayload, ToPayload?) = switch answer {
        case .toStation: (.responding, .station)
        case .toScene: (.responding, .scene)
        case .arrived: (.arrived, nil)
        case .notComing: (.notComing, nil)
        }
        self.init(status: status, to: to, seq: seq, ageS: age)
    }
}
