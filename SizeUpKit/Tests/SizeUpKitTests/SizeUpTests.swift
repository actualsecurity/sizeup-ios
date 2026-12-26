import Foundation
import Testing
@testable import SizeUpAPI
@testable import SizeUpKit

typealias Detail = Components.Schemas.IncidentDetail

func fixture(_ name: String) throws -> [String: Any] {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
}

/// The spec's own example call, with some of its fields replaced.
func call(_ changes: [String: Any] = [:]) throws -> SizeUp {
    let json = try fixture("IncidentDetail").merging(changes) { $1 }
    return SizeUp(try JSONDecoder().decode(Detail.self, from: JSONSerialization.data(withJSONObject: json)))
}

func note(_ id: Int, _ category: String, _ priority: Int?, _ text: String) -> [String: Any] {
    ["id": "\(id)", "category": category, "priority": priority as Any? ?? NSNull(), "text": text, "label": "100 Example Ave",
     "review_due": false, "expires_at": NSNull(), "updated_at": NSNull(), "nearby": false]
}

func item(_ id: Int, _ kind: String, _ priority: Int?, label: String = "", note: String = "") -> [String: Any] {
    ["id": "\(id)", "kind": kind, "label": label, "note": note, "lat": 41.5, "lon": -73.5, "level": NSNull(),
     "priority": priority as Any? ?? NSNull(), "review_due": false, "nearby": false]
}

func unit(_ name: String, _ status: String, _ times: [String: Double] = [:]) -> [String: Any] {
    var unit: [String: Any] = ["unit_id": name, "name": name, "status": status]
    for time in ["dispatched_at", "enroute_at", "onscene_at", "cleared_at"] { unit[time] = times[time] ?? NSNull() }
    return unit
}

@Test func theSpecsExampleReadsAsACall() throws {
    let call = try call()
    #expect(call.kind == "Structure fire")
    #expect(call.address == "100 Example Ave")
    #expect(call.crossStreets == "Sample St")
    #expect(call.isEmergency && call.isOpen)
    #expect(call.point?.latitude == 41.5)
    #expect(call.facts[.access]?.map(\.text) == ["Knox box at the side door"])
    #expect(call.facts[.protection]?.map(\.title) == ["FDC"])
}

@Test func whatCanHurtSomeoneComesFirst() throws {
    let call = try call([
        "premise": [note(1, "access", 1, "Gate code at the desk"), note(2, "animals", 2, "Two dogs"),
                    note(3, "hazard", 1, "Ceiling height <6 ft, collapse risk")],
        "preplan": [item(1, "hazmat_storage", 1, label: "Pool chemicals"), item(2, "fdc", 2)],
    ])
    #expect(call.critical.map(\.text) == ["Ceiling height <6 ft, collapse risk", "Pool chemicals", "Gate code at the desk"])
}

@Test func theHubsRankingOfNotesIsKept() throws {
    let call = try call(["premise": [note(9, "hoarding", 2, "first"), note(1, "hazard", 2, "second")]])
    #expect(call.facts[.hazards]?.map(\.text) == ["first", "second"])
}

/// A fact the app doesn't understand must still reach the person.
@Test func nothingTheHubSendsIsLeftOut() throws {
    let kinds = ["knox_box", "fdc", "standpipe_riser", "sprinkler_valve", "alarm_panel", "gas_shutoff", "electric_shutoff",
                 "water_shutoff", "elevator", "roof_access", "gate_access", "hazmat_storage", "solar_disconnect", "other",
                 "a_kind_added_next_year", ""]
    let categories = ["hazard", "access", "medical", "animals", "hoarding", "other", "a category added next year", ""]
    let call = try call([
        "premise": categories.enumerated().map { note($0, $1, $0 % 4, "note \($0)") },
        "preplan": kinds.enumerated().map { item($0, $1, $0 % 4, note: "point \($0)") },
    ])
    let facts = call.facts.values.flatMap(\.self)
    #expect(facts.count == kinds.count + categories.count)
    #expect(Set(facts.map(\.id)).count == facts.count)
    #expect(facts.allSatisfy { !$0.title.isEmpty && !$0.text.isEmpty })
    #expect(call.critical.count == facts.filter(\.isHighPriority).count)
}

@Test func aPointsLabelIsNotSaidTwice() throws {
    let call = try call(["preplan": [item(1, "gas_shutoff", nil, label: "Gas shutoff", note: "Side D"),
                                     item(2, "gas_shutoff", nil, label: "Main valve", note: "Basement")]])
    #expect(call.facts[.shutoffs]?.map(\.text) == ["Side D", "Main valve. Basement"])
}

@Test func unitsAreListedByHowFarAlongTheyAre() throws {
    let call = try call(["units": [
        unit("E99", "DP", ["dispatched_at": 10]), unit("L98", "RS", ["enroute_at": 30]), unit("E97", "RS", ["enroute_at": 20]),
        unit("C96", "OL", ["onscene_at": 40]), unit("E95", "OL", ["onscene_at": 35, "cleared_at": 50]), unit("X94", "ZZ"),
    ]])
    #expect(call.units.map(\.name) == ["C96", "E97", "L98", "E99", "X94", "E95"])
    #expect(call.units.map(\.progress) == [.onScene, .responding, .responding, .dispatched, .other, .clear])
    #expect(call.units[0].status == "On location")
    #expect(call.units[4].status == "ZZ")                    // no word for it: its code, never a blank
}

@Test func aCallWithNothingKnownIsStillACall() throws {
    let call = try call(["type": "NEW-TYPE", "subtype": "", "unit": "Apt 3B", "lat": NSNull(), "lon": NSNull(), "number": NSNull(),
                         "units": [Any](), "premise": [Any](), "preplan": [Any](), "status": "queued"])
    #expect(call.kind == "NEW-TYPE" && call.detail.isEmpty)
    #expect(call.address == "100 Example Ave, Apt 3B")
    #expect(call.point == nil && call.critical.isEmpty && call.isOpen)
}

@Test func aFactFoundByItsPlaceSaysWhoseItMayBe() throws {
    var beside = note(1, "hazard", 1, "Truss roof"), here = note(3, "medical", 2, "Oxygen"), point = item(1, "fdc", 2)
    here["nearby"] = true                                           // by its place, but named as the call's own address
    beside["nearby"] = true
    beside["label"] = "102 Example Ave"
    point["nearby"] = true
    let call = try call(["premise": [beside, note(2, "access", 2, "Side door"), here], "preplan": [point]])
    #expect(call.facts[.hazards]?.first?.nearby == "102 Example Ave")
    #expect(call.facts[.protection]?.first?.nearby == "")
    #expect(call.facts[.access]?.first?.nearby == nil && call.facts[.occupants]?.first?.nearby == nil)
}

@Test func aRigTheHubOnlyAssumesIsMarked() throws {
    var assumed = unit("E61", "DISP")
    assumed["assumed"] = true
    let units = try call(["units": [unit("E60", "OS"), assumed]]).units
    #expect(units.filter(\.isAssumed).map(\.name) == ["E61"])
}
