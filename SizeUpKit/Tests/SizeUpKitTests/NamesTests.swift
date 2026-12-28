import Foundation
import Testing
@testable import SizeUpAPI
@testable import SizeUpKit
import SizeUpLock

// The lists are edited in the console's Settings: the hub's name for a code wins over the app's own.

private func rig(_ changes: [String: Any]) throws -> Rig {
    var json = try fixture("Unit").merging(["incident_ids": [String](), "out_of_service": ""]) { $1 }
    (json["status_name"], json["status_role"]) = (nil, nil)
    let data = try JSONSerialization.data(withJSONObject: json.merging(changes) { $1 })
    return Rig(try JSONDecoder().decode(Components.Schemas.Unit.self, from: data), names: .bundled)
}

@Test func aTypeTheAppDoesNotKnowIsShownByTheHubsName() throws {
    let call = try call(["type": "NEWT", "type_name": "Drone fire", "subtype": "BATT", "subtype_name": "Battery"])
    #expect(call.kind == "Drone fire")
    #expect(call.detail == "Battery")
}

@Test func aRenamedTypeIsShownByItsNewName() throws {
    #expect(try call(["type": "STRU", "type_name": "Building fire"]).kind == "Building fire")
}

/// The hub keeps naming a retired item. An older hub names nothing: the app's own word, else the code.
@Test func aRetiredTypeKeepsTheHubsNameAndAnOlderHubNeedsNone() throws {
    #expect(try call(["type": "OLDT", "type_name": "Ambulance assist"]).kind == "Ambulance assist")
    #expect(try call(["type": "STRU", "type_name": NSNull()]).kind == Names.bundled.type("STRU"))
    #expect(Names.bundled.type("STRU") != "STRU")
    #expect(try call(["type": "OLDT", "type_name": ""]).kind == "OLDT")
}

@Test func aUnitOnACallFollowsItsStatusRole() throws {
    var added = unit("E60", "ZZ")
    (added["status_name"], added["status_role"]) = ("At the hydrant", "onscene")
    var older = unit("E61", "OL")
    var demoted = unit("E62", "OL")
    (demoted["status_name"], demoted["status_role"]) = ("Lunch", "")
    older["name"] = "E61"
    let units = try call(["units": [demoted, added, older]]).units
    #expect(units.map(\.name) == ["E60", "E61", "E62"])
    #expect(units.map(\.status) == ["At the hydrant", "On location", "Lunch"])
    #expect(units.map(\.progress) == [.onScene, .onScene, .other])
}

@Test func theBoardFollowsTheStatusRole() throws {
    #expect(try rig(["status": "ZZ", "status_name": "Back in quarters", "status_role": "free"]).state == .available)
    let added = try rig(["status": "ZZ", "status_name": "Broken", "status_role": "oos"])
    #expect(added.state == .outOfService && added.status == "Broken")
    #expect(try rig(["status": "ZZ", "status_role": "enroute", "incident_ids": ["1042"]]).state == .onCall(.responding))
    #expect(try rig(["status": "AV", "status_name": "Training", "status_role": ""]).state == .other)
    // (freed from a call, and not said to be able to go)
    #expect(try rig(["status": "FR", "status_role": "free"]).state == .other)
    // An older hub: as before.
    #expect(try rig(["status": "AQ"]).state == .available)
    #expect(try rig(["status": "OS"]).state == .outOfService)
    #expect(try rig(["status": "ZZ"]).state == .other)
    #expect(try rig(["status": "ZZ"]).status == "ZZ")
}

/// Nothing stored on the phone changed its shape: a card left by the version before still reads, with the words it had.
@Test func aCardStoredByAnOlderVersionStillReads() throws {
    let stored = #"{"calls":[{"id":"1042","type":"Structure fire","address":"100 Example Ave","isEmergency":true,"opened":1000,"isGoing":false}],"asOf":1000}"#
    let card = try JSONDecoder().decode(LockedCard.self, from: Data(stored.utf8))
    #expect(card.calls.first?.type == "Structure fire")
}
