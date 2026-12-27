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
    /// Another one when anything of this has changed.
    let mark: String
}

/// The hub's list of them, and when it was heard.
public struct HeardAlerts: Sendable {
    /// The open ones first, each the newest first; the others ended in the last day.
    public let items: [HeardAlert]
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

    /// The ones above the calls now, and those findable below. The rules are a possible call's (`PossibleCall`): old news is
    /// marked, and older news doesn't stand there as if it were now; one that ended says so for a while, and goes.
    /// `calls`: those on the list, which take the place of theirs. `alarms`: those said over the screen already.
    public func rows(at instant: ContinuousClock.Instant, calls: Set<SizeUp.ID>, alarms: Set<Alarm.ID> = []) -> (above: [Row], earlier: [Row]) {
        let unread = max(0, (instant - heard) / .seconds(1)), now = asOf + unread
        var above: [Row] = [], earlier: [Row] = []
        for item in items {
            let row = Row(alert: item, unread: unread < PossibleCall.old || !item.isOpen ? nil : Int(unread / 10) * 10)
            if item.isOpen, item.alarmID.map(alarms.contains) == true { continue }
            let isAbove = if item.isOpen { item.callID == nil }
                else { item.callID.map(calls.contains) != true && item.ended.map { now.timeIntervalSince($0) < PossibleCall.canceledFor } == true }
            if isAbove, unread < PossibleCall.tooOld { above.append(row) }
            else if item.ended.map({ now.timeIntervalSince($0) < Self.kept }) ?? true { earlier.append(row) }
        }
        return (above, earlier)
    }

    /// The open ones near that call, for its page.
    public func near(_ call: SizeUp.ID, at instant: ContinuousClock.Instant) -> [Row] {
        rows(at: instant, calls: []).above.filter { $0.alert.isOpen && $0.alert.nearID == call }
    }

    /// The one that alert is about; nil while the list doesn't have it. An aircraft's emergency goes out as its alarm's.
    public func id(for alert: PushAlert.ID) -> HeardAlert.ID? {
        guard alert.hasPrefix(PushAlert.squawk) else { return alert }
        return items.first { $0.alarmID == String(alert.dropFirst(PushAlert.squawk.count)) }?.id
    }

    private static let kept = 24 * 3600.0
}

/// One of them with all that was heard and seen.
public struct HeardDetail: Sendable {
    public struct Fact: Hashable, Sendable { public let label, text: String }

    public struct Aircraft: Hashable, Sendable {
        /// "N100EX · C560", and "4.2 NM from HPN · 1,400 ft". Either may be empty.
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
        mark = one.rev
    }
}

extension HeardDetail {
    init(_ answer: Components.Schemas.PrealertDetail) {
        func joined(_ parts: String?...) -> String { parts.compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · ") }
        let more = answer.value2
        let alert = HeardAlert(answer.value1)
        self.alert = alert
        facts = more.facts.map { Fact(label: $0.label, text: $0.text) }
        place = joined(more.place?.label, more.place?.town)
        let isApproximate = more.place?.approximate ?? false
        isPlaceApproximate = isApproximate
        let point = more.place.flatMap { Point($0.lat, $0.lon) }
        self.point = point
        // (never drawn closer than it was said: a point alone would pass for the address)
        ring = point.map { Self.ring(around: $0, metres: max(more.place?.radiusM ?? 0, isApproximate ? 150 : 15)) } ?? []
        aircraft = more.aircraftWords.map {
            Aircraft(name: joined($0.callsign, $0._type), whereabouts: joined($0.distance, $0.altitude), match: $0.match ?? "",
                     asOf: $0.asOf.map(Date.init(timeIntervalSince1970:)))
        }
        // (one with neither words nor sound says nothing)
        let kept = more.transmissions.filter { !$0.value1.text.isEmpty || $0.value1.hasAudio || $0.value1.emergency }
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
