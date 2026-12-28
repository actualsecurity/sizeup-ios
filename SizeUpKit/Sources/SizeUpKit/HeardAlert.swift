import Foundation
import SizeUpAPI

/// Something heard or seen that may become a call: an airport alert, an aircraft's emergency, a word on the radio
/// (the hub's `prealert`, sizeup docs/mobile-api.md 4.5). All of them are one kind of thing; where one is from is only said.
public struct HeardAlert: Hashable, Sendable, Identifiable {
    /// The same as its push's.
    public let id: String
    /// About an aircraft: only for the picture beside it.
    public let isAirport: Bool
    /// "60 Control", "HPN ATC", "ADS-B".
    public let source: String
    public let title: String
    /// One line; empty when nothing more is known.
    public let about: String
    public let since: Date
    public let isOpen: Bool
    public let ended: Date?
    /// How it ended, in the hub's words; empty while it is open.
    public let ending: String
    /// The call it became, or belongs to.
    public let callID: SizeUp.ID?
    /// One of our open calls it is near, without being of it.
    public let nearID: SizeUp.ID?
    /// The emergency alarm that says the same.
    public let alarmID: Alarm.ID?
    public let isDrill: Bool
    /// Nobody has been sent. False also when the hub doesn't know.
    public let isUndispatched: Bool
    /// Another one when anything of this has changed.
    let mark: String
}

/// The hub's list of them, and when it was heard.
public struct HeardAlerts: Sendable {
    /// The open ones first, each the newest first; the others ended in the last day.
    public internal(set) var items: [HeardAlert]
    /// The hub's time of saying this, and this phone's own count from when it was heard (which no clock setting moves).
    public let asOf: Date
    public var heard = ContinuousClock.now

    public static var empty: HeardAlerts { HeardAlerts(items: [], asOf: .distantPast) }

    public struct Row: Equatable, Sendable, Identifiable {
        public let alert: HeardAlert
        /// How long since the hub was last heard, in tens of seconds, once that is worth saying. Not of one that ended: that stays so.
        public let unread: Int?
        public var id: HeardAlert.ID { alert.id }
    }

    /// The ones above the calls now, and the past ones. The rules are a possible call's (`PossibleCall`): old news is
    /// marked, and older news doesn't stand there as if it were now; one that ended says so for a while, and goes.
    /// `calls`: those on the list, which take the place of theirs. `alarms`: those said over the screen already.
    public func rows(at instant: ContinuousClock.Instant, calls: Set<SizeUp.ID>, alarms: Set<Alarm.ID> = []) -> (above: [Row], earlier: [Row]) {
        let unread = max(0, (instant - heard) / .seconds(1)), now = asOf + unread
        var above: [Row] = [], earlier: [Row] = []
        for item in items {
            let row = Row(alert: item, unread: unread < PossibleCall.old || !item.isOpen ? nil : Int(unread / 10) * 10)
            if item.isOpen, item.alarmID.map(alarms.contains) == true { continue }
            let isAbove = if item.isOpen { item.callID == nil }
                else { item.callID.map(calls.contains) != true && item.ended.map { now.timeIntervalSince($0) < Self.endedFor } == true }
            if isAbove, unread < PossibleCall.tooOld { above.append(row) }
            else if item.ended.map({ now.timeIntervalSince($0) < Self.kept }) ?? true { earlier.append(row) }
        }
        return (above, earlier)
    }

    /// The open ones near that call, for its page.
    public func near(_ call: SizeUp.ID, at instant: ContinuousClock.Instant) -> [Row] {
        rows(at: instant, calls: []).above.filter { $0.alert.isOpen && $0.alert.nearID == call }
    }

    /// Those that call was made of, for its page: the way to all that was heard, open or over.
    public func of(_ call: SizeUp.ID, at instant: ContinuousClock.Instant) -> [Row] {
        let all = rows(at: instant, calls: [call])
        return (all.above + all.earlier).filter { $0.alert.callID == call }
    }

    /// This many stand above the calls: a call must be in sight under them.
    public static let mostAbove = 2

    /// An aircraft's emergency, the airport's alerts, what was heard on the radio, and those that are over: in each the newest first.
    public static func firstFirst(_ rows: [Row]) -> [Row] {
        func rank(_ alert: HeardAlert) -> Int { !alert.isOpen ? 3 : alert.alarmID != nil ? 0 : alert.isAirport ? 1 : 2 }
        return rows.sorted { (rank($0.alert), $1.alert.since) < (rank($1.alert), $0.alert.since) }
    }

    /// The one that alert is about; nil while the list doesn't have it. An aircraft's emergency goes out as its alarm's.
    public func id(for alert: PushAlert.ID) -> HeardAlert.ID? {
        guard alert.hasPrefix(PushAlert.squawk) else { return alert }
        return items.first { $0.alarmID == String(alert.dropFirst(PushAlert.squawk.count)) }?.id
    }

    private static let kept = 24 * 3600.0
    /// How long one that ended still says so above the calls.
    static let endedFor = 300.0
}

/// What this phone knows of them: the hub's list, and those read in full. One event can go by several ids (its alarm's, or
/// its twin's where it was heard two ways), and the hub answers with the one it lists it under: that one goes on.
public struct HeardBook: Sendable {
    public private(set) var list = HeardAlerts.empty
    /// Those opened, kept when a later read fails or they are listed no more, until the hub says they are gone.
    public private(set) var details: [HeardAlert.ID: HeardDetail] = [:]
    public private(set) var readAt: [HeardAlert.ID: Date] = [:]
    public private(set) var failures: [HeardAlert.ID: HubFailure] = [:]
    private var marks: [HeardAlert.ID: String] = [:]
    /// The id the hub answered with, by the one asked for.
    private var names: [String: HeardAlert.ID] = [:]
    /// Those that left the list, as they last stood there.
    private var left: [HeardAlert.ID: HeardAlert] = [:]

    public init() {}

    /// Which one an alert or a row is about, by the id it goes by now. Nothing known: the same, to ask the hub by.
    public func id(for alert: PushAlert.ID) -> HeardAlert.ID {
        var id = list.id(for: alert) ?? alert, seen: Set<HeardAlert.ID> = []
        while !list.items.contains(where: { $0.id == id }), let next = names[id], seen.insert(id).inserted { id = next }
        return id
    }

    /// As it is now, by the newer of the list and its own reading; else as it was last known.
    public func alert(_ id: HeardAlert.ID) -> HeardAlert? {
        let listed = list.items.first { $0.id == id }
        guard let read = details[id] else { return listed ?? left[id] }
        return list.asOf > read.asOf ? listed ?? read.alert : read.alert
    }

    /// The hub's mark of what was read of it.
    public func mark(of id: HeardAlert.ID) -> String? { marks[id] }

    /// Takes the hub's list. Those to be read again, where one is open: changed, or listed no more (its twin may be).
    public mutating func take(_ new: HeardAlerts) -> Set<HeardAlert.ID> {
        let old = list.items, ids = Set(new.items.map(\.id)), known = Set(old), gone = old.filter { !ids.contains($0.id) }
        list = new
        for item in gone { left[item.id] = item }
        for id in ids { left[id] = nil }
        return Set(new.items.filter { !known.contains($0) }.map(\.id)).union(gone.map(\.id))
    }

    /// Takes the hub's answer for `id`; nil: nothing new.
    public mutating func take(_ read: (detail: HeardDetail, mark: String?)?, for id: HeardAlert.ID, at now: Date) {
        let own = read?.detail.alert.id ?? id
        if let read { (details[own], marks[own]) = (read.detail, read.mark) }
        (failures[own], readAt[own]) = (nil, now)
        guard own != id, let read else { return }
        names[id] = own
        names[own] = nil
        // (a list from before that: one row for it, not two)
        if list.asOf <= read.detail.asOf, let row = list.items.firstIndex(where: { $0.id == id }) {
            if list.items.contains(where: { $0.id == own }) { list.items.remove(at: row) } else { list.items[row] = read.detail.alert }
        }
        // (nothing goes that is still on screen: a newer list may have it by the id asked for)
        if self.id(for: id) == own { (details[id], marks[id], failures[id], readAt[id]) = (nil, nil, nil, nil) }
    }

    /// Not there, or not for this person any more: nothing of it stays but what the list says.
    public mutating func fail(_ failure: HubFailure, for id: HeardAlert.ID) {
        failures[id] = failure
        if failure == .notServed { (details[id], marks[id], readAt[id], left[id]) = (nil, nil, nil, nil) }
    }

    /// The hub has them, but not this one. (One that lists none has just none to give.)
    public func isGone(_ id: HeardAlert.ID) -> Bool { failures[id] == .notServed && list.asOf != .distantPast }
}

/// One of them with all that was heard and seen.
public struct HeardDetail: Sendable {
    public struct Fact: Hashable, Sendable, Decodable { public let label, text: String }

    public struct Aircraft: Hashable, Sendable {
        /// "N100EX · C560" ("Probable N100EX · C560" for a guess), and "4.2 NM from HPN · 1,400 ft". Either may be empty.
        public let name, whereabouts: String
        /// How sure it is that this is the one; empty when the hub doesn't say.
        public let match: String
        /// When it was there.
        public let asOf: Date?
    }

    public struct Following: Hashable, Sendable {
        public let channel: String
        /// To listen to it live; nil when that can't be.
        public let key: String?
    }

    public struct Move: Hashable, Sendable {
        public let channel: String
        public let key: String?
        public let at: Date
    }

    public let alert: HeardAlert
    public let facts: [Fact]
    /// It says how sure the alert is, as the alert itself does. Not from a hub before that: the alert says more then.
    public let saysHowSure: Bool
    /// Empty: none was heard.
    public let place: String
    public let isPlaceApproximate: Bool
    /// Its middle, and the ring around where it may be; nil and empty when there are only words.
    public let point: Point?
    public let ring: [Point]
    public let aircraft: [Aircraft]
    /// The latest first, as a call has them: what raised it and what came after.
    public let radio: [RadioLine]
    /// Those of them that raised it.
    public let raisedBy: Set<RadioLine.ID>
    /// The channel its radio is on now.
    public let following: Following?
    /// Where its radio went.
    public let moved: Move?
    /// More of it may come.
    public let isRadioOpen: Bool
    /// There was more after it than is listed.
    public let isRadioCut: Bool
    public let asOf: Date

    /// The channel to listen to for it.
    public var liveKey: String? { following == nil ? moved?.key : following?.key }
    public var heard: [RadioLine] { radio.filter { raisedBy.contains($0.id) } }
    public var after: [RadioLine] { radio.filter { !raisedBy.contains($0.id) } }
}

extension HeardAlert {
    init(_ one: Components.Schemas.Prealert) {
        (id, isAirport, source, title, about) = (one.id, one.source == "airport", one.sourceName, one.title, one.about)
        since = Date(timeIntervalSince1970: one.at)
        isOpen = one.status == "open"
        ended = one.endedAt.map(Date.init(timeIntervalSince1970:))
        // (a status this version doesn't know is an end)
        ending = isOpen ? "" : one.endText ?? ""
        callID = one.incidentId.flatMap { $0.isEmpty ? nil : $0 }
        nearID = one.nearIncidentId.flatMap { $0.isEmpty ? nil : $0 }
        alarmID = one.alarmId.flatMap { $0.isEmpty ? nil : $0 }
        isDrill = one.drill ?? false
        isUndispatched = isOpen && one.dispatched == false
        mark = one.rev
    }
}

extension HeardDetail {
    init(_ answer: Components.Schemas.PrealertDetail) {
        func joined(_ parts: String?...) -> String { parts.compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · ") }
        let more = answer.value2
        let alert = HeardAlert(answer.value1)
        self.alert = alert
        // (how sure the alert itself is comes first)
        let sure = joined(more.confidence?.capitalized, more.confidencePercent.map { "\($0)%" })
        saysHowSure = !sure.isEmpty
        facts = (sure.isEmpty ? [] : [Fact(label: String(localized: "Confidence"), text: sure)]) + more.facts.compactMap { $0.read() }
        place = joined(more.place?.label, more.place?.town)
        let isApproximate = more.place?.approximate ?? false
        isPlaceApproximate = isApproximate
        let point = more.place.flatMap { Point($0.lat, $0.lon) }
        self.point = point
        // (never drawn closer than it was said: a point alone would pass for the address)
        ring = point.map { Self.ring(around: $0, metres: max(more.place?.radiusM ?? 0, isApproximate ? 150 : 15)) } ?? []
        let seen: [Components.Schemas.PrealertAircraft] = more.aircraftWords.compactMap { $0.read() }
        aircraft = seen.map {
            let name = joined($0.callsign, $0._type)
            // (a guess is called one in the name itself, as the row has it)
            let isGuess = !name.isEmpty && $0.match?.lowercased().hasPrefix("probable") == true
            return Aircraft(name: isGuess ? "Probable \(name)" : name, whereabouts: joined($0.distance, $0.altitude), match: $0.match ?? "",
                     asOf: $0.asOf.map(Date.init(timeIntervalSince1970:)))
        }
        // (one with neither words nor sound says nothing)
        let lines: [Components.Schemas.PrealertTransmission] = more.transmissions.compactMap { $0.read() }
        let kept = lines.filter { !$0.value1.text.isEmpty || $0.value1.hasAudio || $0.value1.emergency }
        radio = kept.map { RadioLine($0.value1) }.sorted { $0.at > $1.at }
        raisedBy = Set(kept.filter(\.value2.evidence).map(\.value1.id))
        following = more.following.map { Following(channel: $0.channel, key: $0.channelKey.flatMap { $0.isEmpty ? nil : $0 }) }
        moved = more.moved.map { Move(channel: $0.channel, key: $0.channelKey.flatMap { $0.isEmpty ? nil : $0 }, at: Date(timeIntervalSince1970: $0.at)) }
        isRadioOpen = more.radioOpen ?? alert.isOpen
        isRadioCut = more.radioCapped ?? false
        asOf = Date(timeIntervalSince1970: more.serverTime)
    }

    static func ring(around point: Point, metres: Double) -> [Point] {
        let north = metres / 111_320, east = north / max(0.01, cos(point.latitude * .pi / 180))
        return (0..<48).map { step in
            let turn = Double(step) / 48 * 2 * .pi
            return Point(latitude: point.latitude + north * cos(turn), longitude: point.longitude + east * sin(turn))
        }
    }
}

extension RadioLine {
    init(_ row: Components.Schemas.RadioRow) {
        self.init(id: row.id, at: Date(timeIntervalSince1970: row.at), channel: row.channel, who: row.unit, words: row.text, isEmergency: row.emergency, hasAudio: row.hasAudio)
    }
}

extension HubClient {
    /// Nil when nothing has changed since the answer marked `since`. `notServed`: the hub has no such one for this
    /// person, or none at all.
    public func heardAlert(_ id: HeardAlert.ID, since: String?) async throws(HubFailure) -> (detail: HeardDetail, mark: String?)? {
        let answer = try await reaching { try await api.getPrealert(path: .init(id: id), headers: .init(ifNoneMatch: since)) }
        switch answer {
        case .ok(let ok): return (HeardDetail(try reading { try ok.body.json }), ok.headers.eTag)
        case .notModified: return nil
        case .unauthorized: throw .signInNeeded
        case .notFound: throw .notServed
        case .default(let status, _): throw HubFailure(status: status)
        }
    }
}
