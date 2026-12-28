import Foundation
import OpenAPIRuntime
import SizeUpAPI

// The lists in the hub's answer are read a row at a time (Tools/vendor-spec.py, LOOSE): one row this version can't read
// never takes the others, or the calls, with it. A unit or a pre-alert like that is left out. A call or an alarm never
// is: what can be read of it is shown, and that there is one when nothing can.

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
            if decoded(one) != nil {
                fields = one
                lost.remove(name)
            } else if let list = value as? [Any] {
                one[name] = list.filter { entry in
                    var alone = fields
                    alone[name] = [entry]
                    return decoded(alone) != nil
                }
                if decoded(one) != nil { fields = one }
                lost.insert(name)
            }
        }
        return decoded(fields).map { ($0, lost) }
    }

    /// Its fields; nil when it has none.
    private var said: [String: Any]? {
        (try? JSONEncoder().encode(self)).flatMap { try? JSONSerialization.jsonObject(with: $0, options: .fragmentsAllowed) } as? [String: Any]
    }

    /// Its id, else one by its place in the list.
    fileprivate func id(or place: String) -> String { (said?["id"] as? NSNumber)?.stringValue ?? "unread-\(place)" }
}

extension SizeUp {
    /// The fields whose loss a reader has to be told of.
    private static let seen: Set = ["status", "type", "subtype", "emergency", "address", "unit", "cross_street", "place",
                                    "lat", "lon", "remarks", "created_at", "units"]

    /// A row of the list of calls. A call never vanishes: one that can't be read in full says so in its remarks.
    static func board(_ row: OpenAPIValueContainer, at index: Int, asOf: Double) -> SizeUp? {
        if let call: Components.Schemas.Incident = row.read() { return SizeUp(call, asOf: asOf) }
        let none = NSNull()
        // (open, and no older than this answer, where the row doesn't say)
        let blank: [String: Any] = [
            "id": row.id(or: "\(index)"), "number": none, "status": "active", "type": "Call", "subtype": "", "emergency": false,
            "received_via": "", "priority": none, "address": "", "unit": "", "cross_street": "", "place": "", "lat": none,
            "lon": none, "remarks": "", "disposition": "", "source": "", "created_at": asOf, "accepted_at": none,
            "closed_at": none, "until_at": none, "last_event_id": none, "units": [Any](), "rev": "",
        ]
        guard let (read, lost): (Components.Schemas.Incident, Set<String>) = row.salvage(over: blank) else { return nil }
        var call = read
        if lost.contains("address"), call.address.isEmpty {
            call.address = call.place.isEmpty ? String(localized: "Address not read") : call.place
        }
        if !lost.isDisjoint(with: seen) {
            call.remarks = [String(localized: "Not all of this call could be read."), call.remarks].filter { !$0.isEmpty }.joined(separator: " ")
        }
        return SizeUp(call, asOf: asOf)
    }
}

extension Components.Schemas.Alarm {
    /// A row of the list of alarms. One that can't be read stays, as raised and not seen unless it plainly says otherwise.
    static func board(_ row: OpenAPIValueContainer, at index: Int) -> Self? {
        if let alarm: Self = row.read() { return alarm }
        let none = NSNull()
        let blank: [String: Any] = [
            "id": row.id(or: "alarm-\(index)"), "state": "open", "level": "alarm", "at": none, "created_at": none,
            "what": String(localized: "Alarm that couldn't be read"), "who": "", "channel": "", "text": "", "emergency": true,
            "drill": false, "source": "", "subject": "", "incident_id": none, "incident_number": none, "has_clip": false,
            "quiet": false, "ack_by": "", "ack_at": none, "clear_by": "", "clear_at": none, "rev": "",
        ]
        let salvaged: (row: Self, lost: Set<String>)? = row.salvage(over: blank)
        return salvaged?.row
    }
}
