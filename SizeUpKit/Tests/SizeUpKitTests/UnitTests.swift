import Foundation
import Testing
@testable import SizeUpAPI
@testable import SizeUpKit

/// The spec's own example unit, with some of its fields replaced.
private func unit(_ changes: [String: Any]) throws -> Components.Schemas.Unit {
    let json = try fixture("Unit").merging(["incident_ids": [], "out_of_service": "", "status": "AV", "board": "main"]) { $1 }.merging(changes) { $1 }
    return try JSONDecoder().decode(Components.Schemas.Unit.self, from: JSONSerialization.data(withJSONObject: json))
}

private func state(_ changes: [String: Any]) throws -> Rig.State? { Rig.board([try unit(changes)]).first?.state }

@Test func aUnitsStateIsReadFromItsCallThenItsStatus() throws {
    #expect(try state([:]) == .available)
    #expect(try state(["status": "AQ"]) == .available)
    #expect(try state(["status": "RS", "incident_ids": ["7"]]) == .onCall(.responding))
    #expect(try state(["status": "OS", "incident_ids": ["7"]]) == .onCall(.other))
    #expect(try state(["status": "AV", "incident_ids": ["7"]]) == .onCall(.clear))
    #expect(try state(["status": "OS", "out_of_service": "Pump test"]) == .outOfService)
    #expect(try state(["out_of_service": "Pump test"]) == .outOfService)
    #expect(try state(["status": "UNMANNED"]) == .outOfService)
}

@Test func aStatusTheAppDoesNotKnowIsNeverCalledAvailable() throws {
    #expect(try state(["status": "ZZ"]) == .other)
    #expect(try state(["status": "ST"]) == .other)
    #expect(try state(["status": ""]) == .other)
}

@Test func aUnitThatDidNotRespondIsNotCalledAvailable() throws {
    for status in ["FR", "NR", "CN", "CE"] { #expect(try state(["status": status]) == .other) }
}

@Test func aDepartmentsPlaceholderIsNoUnitUntilItIsOnACall() throws {
    #expect(try state(["name": "DPT900"]) == nil)
    #expect(try state(["name": "DPT900", "status": "DP", "incident_ids": ["7"]]) == .onCall(.dispatched))
}

@Test func anotherDepartmentsUnitShowsOnlyWhileOnACall() throws {
    #expect(try state(["board": "ma-rye"]) == nil)
    #expect(try state(["board": "ma-rye", "status": "DP", "incident_ids": ["7"]]) == .onCall(.dispatched))
}
