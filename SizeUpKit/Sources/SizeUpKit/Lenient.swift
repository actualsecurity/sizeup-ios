import Foundation
import OpenAPIRuntime
import SizeUpAPI

// The lists in the hub's answer are read a row at a time (Tools/vendor-spec.py, LOOSE): one row this version can't read
// never takes the others, or the calls, with it. A unit or a pre-alert like that is left out. A call never is, and an
// alarm only when nothing says it is one: what can be read of it is shown, and that there is a call when nothing can.

extension OpenAPIValueContainer {
    /// Nil when it isn't one.
    func read<Row: Decodable>(_: Row.Type = Row.self) -> Row? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return try? JSONDecoder().decode(Row.self, from: data)
    }

    /// Field by field: what `blank` has, with every field of this that can be read laid over it, and of a list every
    /// entry that can. `lost`: the fields of `blank` that are still its own, and lists that are short of an entry.
    fileprivate func salvage<Row: Decodable>(over blank: [String: Any]) -> (row: Row, lost: Set<String>)? {
        func decoded(_ fields: [String: Any]) -> Row? {
            guard let data = try? JSONSerialization.data(withJSONObject: fields) else { return nil }
            return try? JSONDecoder().decode(Row.self, from: data)
        }
        var fields = blank, lost = Set(blank.keys)
        for (name, value) in said ?? [:] {
            var one = fields
            one[name] = value
            // (0 and 1 are a no and a yes, and a number for an id is that id)
            if decoded(one) == nil, let number = value as? Int {
                if number == 0 || number == 1 { one[name] = number == 1 }
                if name == "id" { one[name] = String(number) }
            }
            if decoded(one) != nil {
                fields = one
                lost.remove(name)
            } else if let list = value as? [Any] {
                func reads(_ entry: Any) -> Bool {
                    var alone = fields
                    alone[name] = [entry]
                    return decoded(alone) != nil
                }
                // (the same of a no and a yes inside an entry)
                one[name] = list.compactMap { entry -> Any? in
                    if reads(entry) { return entry }
                    guard var said = entry as? [String: Any] else { return nil }
                    for (key, value) in said {
                        guard let number = value as? Int, number == 0 || number == 1 else { continue }
                        var other = said
                        other[key] = number == 1
                        if reads(other) { said = other }
                    }
                    return reads(said) ? said : nil
                }
                if decoded(one) != nil {
                    fields = one
                    // (nothing short, nothing to tell)
                    if (one[name] as? [Any])?.count == list.count { lost.remove(name) } else { lost.insert(name) }
                }
            }
        }
        return decoded(fields).map { ($0, lost) }
    }

    /// Its fields; nil when it has none.
    fileprivate var said: [String: Any]? {
        (try? JSONEncoder().encode(self)).flatMap { try? JSONSerialization.jsonObject(with: $0, options: .fragmentsAllowed) } as? [String: Any]
    }

}

extension SizeUp {
    /// The id of a row that had none that could be read: by its place in the list.
    private static let nameless = "unread-"

    /// Nothing said of such a call can reach the hub.
    public static func isNameless(_ id: ID) -> Bool { id.hasPrefix(nameless) }

    /// When it came in couldn't be read: no time is said of it, and every call with a known one is newer.
    public var isTimeUnknown: Bool { created == .distantPast }

    /// The fields whose loss a reader has to be told of.
    private static let seen: Set = ["status", "type", "subtype", "emergency", "address", "unit", "cross_street", "place",
                                    "lat", "lon", "remarks", "created_at", "units"]

    /// A row of the list of calls. A call never vanishes: one that can't be read in full says so in its remarks.
    static func board(_ row: OpenAPIValueContainer, at index: Int, asOf: Double) -> SizeUp? {
        if let call: Components.Schemas.Incident = row.read() { return SizeUp(call, asOf: asOf) }
        let none = NSNull()
        // (open, and no older than this answer, where the row doesn't say)
        let blank: [String: Any] = [
            "id": nameless + "\(index)", "number": none, "status": "active", "type": "Call", "subtype": "", "emergency": false,
            "received_via": "", "priority": none, "address": "", "unit": "", "cross_street": "", "place": "", "lat": none,
            "lon": none, "remarks": "", "disposition": "", "source": "", "created_at": asOf, "accepted_at": none,
            "closed_at": none, "until_at": none, "last_event_id": none, "units": [Any](), "rev": "",
        ]
        guard let (read, lost): (Components.Schemas.Incident, Set<String>) = row.salvage(over: blank) else { return nil }
        var call = read
        if lost.contains("address"), call.address.isEmpty {
            call.address = call.place.isEmpty ? String(localized: "Address not read") : call.place
        }
        // (nothing says it went well for anybody: never put away among the notices)
        if lost.contains("emergency") { call.notice = nil }
        if lost.contains("status"), call.closedAt != nil { call.status = "closed" }
        if !lost.isDisjoint(with: seen) {
            call.remarks = [String(localized: "Not all of this call could be read."), call.remarks].filter { !$0.isEmpty }.joined(separator: " ")
        }
        var size = SizeUp(call, asOf: asOf)
        if lost.contains("created_at") { size.created = .distantPast }
        return size
    }
}

extension Components.Schemas.Alarm {
    /// A row of the list of alarms. One that can't be read stays, as raised and not seen unless it plainly says otherwise.
    /// Nil only when nothing says it is an alarm (no id, state, level or name of it): the banner over every screen can't
    /// be put away.
    static func board(_ row: OpenAPIValueContainer, at index: Int) -> Self? {
        if let alarm: Self = row.read() { return alarm }
        let none = NSNull()
        let blank: [String: Any] = [
            "id": "unread-alarm-\(index)", "state": "open", "level": "alarm", "at": none, "created_at": none,
            "what": String(localized: "Alarm that couldn't be read"), "who": "", "channel": "", "text": "", "emergency": true,
            "drill": false, "source": "", "subject": "", "incident_id": none, "incident_number": none, "has_clip": false,
            "quiet": false, "ack_by": "", "ack_at": none, "clear_by": "", "clear_at": none, "rev": "",
        ]
        let salvaged: (row: Self, lost: Set<String>)? = row.salvage(over: blank)
        guard let salvaged, !salvaged.lost.isSuperset(of: ["id", "state", "level", "what"]) else { return nil }
        return salvaged.row
    }
}
