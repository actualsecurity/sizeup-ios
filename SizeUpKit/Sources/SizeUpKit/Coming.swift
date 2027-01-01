import Foundation
import SizeUpAPI

/// A member, as the others see them.
public struct Member: Hashable, Sendable, Identifiable {
    public let id, name, callsign: String
    /// Rank, then qualifications, as the admins have them. None without profiles.
    public let titles: [Title]
    /// Their primary unit, by board code: "E99", or a chief's number. Empty for none.
    public let unit: String

    static let unnamed = "Name not set"

    init(_ person: Components.Schemas.Person) {
        titles = (person.rank.map { [Title($0)] } ?? []) + (person.quals ?? []).map(Title.init)
        id = person.id
        name = person.name.isEmpty ? Self.unnamed : person.name
        callsign = person.callsign
        unit = person.primaryUnit ?? ""
    }

    /// What stands after the name, in this order, as the website writes it: the unit, the callsign, then rank and
    /// qualifications. Nothing is said twice. A chief officer (their unit is a chief's): the unit only.
    public func after(isChief: Bool) -> (unit: String, callsign: String, titles: [Title]) {
        func same(_ one: String, _ other: String) -> Bool {
            one.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(other.trimmingCharacters(in: .whitespaces)) == .orderedSame
        }
        let isChief = isChief && !unit.isEmpty
        return (same(unit, name) ? "" : unit, isChief || same(callsign, unit) ? "" : callsign, isChief ? [] : titles)
    }

    /// In one line, for a map's label: no callsign there, as on the website.
    public func written(isChief: Bool) -> String {
        let after = after(isChief: isChief)
        return ([name, after.unit] + after.titles.map(\.short)).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// The same as it is read out, the titles in full.
    public func spoken(isChief: Bool, callsign: Bool = true) -> String {
        let after = after(isChief: isChief)
        return ([name, after.unit, callsign ? after.callsign : ""] + after.titles.map(\.name)).filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// A rank or a qualification: "LT", "Lieutenant".
public struct Title: Hashable, Sendable {
    public let short, name: String
    init(_ title: Components.Schemas.Title) { (short, name) = (title.short, title.name) }
}

/// Of those coming to a call, how many have one qualification.
public struct QualCount: Hashable, Sendable, Identifiable {
    public let id, short, name: String
    public let coming, toStation: Int
    init(_ count: Components.Schemas.QualCount) {
        (id, short, name, coming, toStation) = (count.id, count.short, count.name, count.coming, count.toStation)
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
    /// The firehouse and the rig they are getting; nil when they didn't say.
    public let firehouse: SizeUpKit.Place?
    public let rig: NamedRig?
    public let at: Date
    /// Sent by an automation. Only the person's own says so.
    public let isAutomatic: Bool
    /// The hub's `crew`: not the rig's driver as far as is known. Nil: the driver, not known, or the hub doesn't say.
    public internal(set) var crew: Bool?
    public var id: String { member.id }

    init(_ response: Components.Schemas.Response) {
        isAutomatic = response.auto ?? false
        crew = response.crew
        member = Member(response.person)
        place = response.to.flatMap(Place.init)
        eta = response.etaAt.map(Date.init(timeIntervalSince1970:))
        firehouse = response.place.map(SizeUpKit.Place.init)
        rig = response.rig.map(NamedRig.init)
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

/// A rig someone is getting.
public struct NamedRig: Hashable, Sendable {
    public let id, name: String
    init(_ rig: Components.Schemas.RigRef) { (id, name) = (rig.id, rig.name) }
}

/// What a driver or an officer going to the station is asked: which firehouse, then which rig.
public struct RigChoice: Hashable, Sendable {
    public struct Rig: Hashable, Sendable, Identifiable {
        public let id, name, title: String
        public let isSpare: Bool
        /// Dispatched to this call, and not out yet.
        public let isDue: Bool
        /// Its home firehouse's id. Nil: the hub has none for it, so it may be at any.
        public let place: String?
    }

    public let firehouses: [Place]
    /// Those still there to be taken, in the hub's order: the due ones first.
    public let rigs: [Rig]
    /// Those "Responding with the rig" can name (#1401); nil: the hub doesn't offer it.
    public internal(set) var sceneRigs: [Rig]?
    /// The hub's `drives`: `rigs` are those on the person's drivers list, else their company's, main one first. Nil: a
    /// hub from before, and `rigs` is all they are offered.
    public internal(set) var drives: Bool?
    /// Every other rig there is to ride, none of them in `rigs`; `sceneOthers` likewise beside `sceneRigs`.
    public internal(set) var others: [Rig] = []
    public internal(set) var sceneOthers: [Rig] = []
    /// `rigs` holds only the ones an admin listed for this person.
    public let isOwnList: Bool

    init(_ choice: Components.Schemas.RigChoice) {
        firehouses = choice.places.map(Place.init)
        let rig = { (r: Components.Schemas.RigOption) in Rig(id: r.id, name: r.name, title: r.title, isSpare: r.spare, isDue: r.due, place: r.placeId) }
        rigs = choice.rigs.map(rig)
        sceneRigs = choice.sceneRigs?.map(rig)
        drives = choice.drives
        others = (choice.others ?? []).map(rig)
        sceneOthers = (choice.sceneOthers ?? []).map(rig)
        isOwnList = choice.fromList ?? false
    }

    /// "Responding with the rig", for somebody who drives none and has no rig of their own: only the others, as crew.
    public var isSceneCrewOnly: Bool { drives == false && sceneRigs?.isEmpty == true && !sceneOthers.isEmpty }

    /// Nil: those with no firehouse set.
    public func rigs(at place: String?) -> [Rig] { rigs.filter { $0.place == place } }

    /// The firehouses to pick from by somebody taking no rig (#126): their company's by itself, to go on top, and the
    /// rest in the hub's order. `home`: their company's firehouse, by id.
    public func stations(home: String?) -> (own: Place?, others: [Place]) {
        (firehouses.first { $0.id == home }, firehouses.filter { $0.id != home })
    }
}

/// The unit the person's own answer puts on the call (#1422), and what became of it.
public struct MyUnit: Hashable, Sendable {
    public let name: String
    /// "waiting", "on", "not_put", "off", or a word this version doesn't know.
    public let state: String
    public let why: String?
    init(_ unit: Components.Schemas.MyUnit) { (name, state, why) = (unit.name, unit.state, unit.why) }
}

/// Who has answered for a call. Whoever isn't here hasn't been heard from, which is not the same as not coming.
public struct Coming: Hashable, Sendable {
    /// Closed: who had answered by then.
    public let isOpen: Bool
    /// Those there first, then those on the way, then the rest; the earliest answer first.
    public internal(set) var answers: [Answer]
    public var mine: Answer?
    /// Empty without profiles, and when no member has a qualification.
    public let qualCounts: [QualCount]
    /// Nil: this person isn't asked.
    public internal(set) var rigChoice: RigChoice?
    public let myUnit: MyUnit?
    public let asOf: Date
    /// The highest count the hub has from this phone.
    public let last: Int?

    init(_ list: Components.Schemas.ResponseList) {
        isOpen = list.open
        let order: [Statement.Answer?] = [.arrived, .toScene, .toStation, nil, .notComing]
        answers = list.items.map(Answer.init).sorted { (order.firstIndex(of: $0.said)!, $0.at) < (order.firstIndex(of: $1.said)!, $1.at) }
        mine = list.mine.map(Answer.init)
        qualCounts = (list.qualCounts ?? []).map(QualCount.init)
        rigChoice = list.rigChoice.map(RigChoice.init)
        myUnit = list.myUnit.map(MyUnit.init)
        asOf = Date(timeIntervalSince1970: list.serverTime)
        last = list.lastSeq
    }

    public func count(_ said: Statement.Answer, at place: Answer.Place?? = nil) -> Int {
        answers.count { $0.said == said && (place == nil || $0.place == place!) }
    }

    /// Who else has said they are getting a rig, by "To station" or "Responding with the rig", who picked it first
    /// first. Not whoever went to the scene without one, or stood down since.
    public func getting(_ rig: String) -> [Member] {
        holders(of: rig).filter { $0.id != mine?.id }.map(\.member)
    }

    /// Whether this answer rides a rig without driving it, as the hub says (`crew`). A hub that says nothing of it (no
    /// `drives` and no `crew`): whoever picked a rig somebody else already had, by the answers' times.
    public func isCrew(_ answer: Answer) -> Bool {
        guard let rig = answer.rig?.id, holders(of: rig).contains(where: { $0.id == answer.id }) else { return false }
        let isSaid = rigChoice?.drives != nil || mine?.crew != nil || answers.contains { $0.crew != nil }
        return isSaid ? answer.crew == true : holders(of: rig).first?.id != answer.id
    }

    /// Whether anybody, the person too, is known to drive it.
    public func hasDriver(_ rig: String) -> Bool { holders(of: rig).contains { !isCrew($0) } }

    /// Of those `getting` it, who drives.
    public func drivers(of rig: String) -> [Member] {
        holders(of: rig).filter { $0.id != mine?.id && !isCrew($0) }.map(\.member)
    }

    /// Whoever has arrived first: an answer's time is that of its last tap, so arriving moves it past later picks.
    private func holders(of rig: String) -> [Answer] {
        let having: [Statement.Answer?] = [.toStation, .toScene, .arrived]
        return answers.filter { $0.rig?.id == rig && having.contains($0.said) }
            .sorted { ($0.said == .arrived ? 0 : 1, $0.at) < ($1.said == .arrived ? 0 : 1, $1.at) }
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
    /// Set by the phone's arriving at a firehouse, not by hand. An older hub doesn't say.
    public let isAutomatic: Bool

    init(_ duty: Components.Schemas.Duty) {
        isAutomatic = duty.auto ?? false
        isOn = duty.on
        until = duty.until.map(Date.init(timeIntervalSince1970:))
        place = duty.place.map(Place.init)
        changed = duty.updatedAt.map(Date.init(timeIntervalSince1970:))
    }

    public func isOn(at time: Date) -> Bool { isOn && until.map { $0 > time } ?? true }

    /// Set by being at a firehouse, and still there: leaving ends it, not a time. Once they have left, the hub says when it
    /// ends, never more than 4 hours on. An older hub gives a time while they are there too, 12 hours after the phone's
    /// last word.
    public func endsOnLeaving(at time: Date) -> Bool {
        isAutomatic && isOn(at: time) && until.map { $0.timeIntervalSince(time) > 4 * 3600 + 60 } ?? true
    }
}

/// A phone silent for long still has its person listed: the hub ends nothing by time, so the row says how long.
public func hoursUnheard(since heard: Date?, at now: Date) -> Int? {
    guard let heard else { return nil }
    let silent = now.timeIntervalSince(heard)
    return silent > 6 * 3600 ? Int(silent / 3600) : nil
}

/// Who is on duty.
public struct Roster: Hashable, Sendable {
    public struct Entry: Hashable, Sendable, Identifiable {
        public let member: Member
        public let since: Date
        public let until: Date?
        public let place: Place?
        /// Duty by location only: when their phone was last heard. An older hub doesn't say.
        public let heard: Date?
        public var id: String { member.id }
    }

    private let entries: [Entry]
    /// Where one can be on duty. Empty when the hub doesn't ask.
    public let firehouses: [Firehouse]
    public var mine: MyDuty
    public let asOf: Date
    public let last: Int?

    init(_ roster: Components.Schemas.DutyRoster) {
        entries = roster.items.map { Entry(member: Member($0.person), since: Date(timeIntervalSince1970: $0.since), until: $0.until.map(Date.init(timeIntervalSince1970:)), place: $0.place.map(Place.init), heard: $0.heardAt.map(Date.init(timeIntervalSince1970:))) }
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
    init(_ answer: Statement.Answer, getting: Statement.Getting? = nil, seq: Int, age: TimeInterval) {
        let (status, to): (StatusPayload, ToPayload?) = switch answer {
        case .toStation: (.responding, .station)
        case .toScene: (.responding, .scene)
        case .arrived: (.arrived, nil)
        case .notComing: (.notComing, nil)
        }
        // (the hub refuses them with any other answer; to the scene a rig alone is "Responding with the rig")
        let getting: Statement.Getting? = switch answer {
        case .toStation: getting
        case .toScene: getting?.rig.map { .init(place: nil, rig: $0) }
        default: nil
        }
        self.init(status: status, to: to, place: getting?.place, rig: getting?.rig, seq: seq, ageS: age)
    }
}
