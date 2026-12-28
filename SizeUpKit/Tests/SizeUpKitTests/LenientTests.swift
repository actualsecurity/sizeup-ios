import Foundation
import Testing
import SizeUpLock
@testable import SizeUpKit

/// The spec's example of a row, with `changes`, and without `dropped`.
private func row(_ name: String, _ changes: [String: Any] = [:], without dropped: String? = nil) throws -> [String: Any] {
    var row = try fixture(name).merging(changes) { $1 }
    if let dropped { row[dropped] = nil }
    return row
}

private func snapshot(_ changes: [String: Any]) async throws -> HubClient.Board {
    let json: [String: Any] = ["incidents": [try row("Incident")], "units": [try row("Unit")], "alarms": [try row("Alarm")],
                               "prealerts": [try row("Prealert")], "server_time": 1767225900, "epoch": NSNull(), "rev": "0a1b2c3d4e5f6a7b"]
    return try await FakeHub(200, JSONSerialization.data(withJSONObject: json.merging(changes) { $1 })).client().board()
}

/// Each way a row can be unreadable.
enum Fault: CaseIterable {
    case missing, wrongType, notARow

    func spoil(_ name: String, _ field: String) throws -> Any {
        switch self {
        case .missing: try row(name, without: field)
        case .wrongType: try row(name, [field: ["not": "this"]])
        case .notARow: "not a row"
        }
    }
}

@Test func anUnknownExtraFieldChangesNothing() async throws {
    let extra: [String: Any] = ["added_later": ["x": 1]]
    let plain = try await snapshot([:])
    let board = try await snapshot(["incidents": [try row("Incident", extra)], "units": [try row("Unit", extra)],
                                    "alarms": [try row("Alarm", extra)], "prealerts": [try row("Prealert", extra)], "added_later": [1]])
    #expect(board.calls.map(\.remarks) == plain.calls.map(\.remarks) && board.calls.map(\.units) == plain.calls.map(\.units))
    #expect(board.alarms == plain.alarms && board.units == plain.units && board.heardAlerts?.items == plain.heardAlerts?.items)
    #expect(plain.calls.first?.remarks == "Smoke from the second floor, occupants out" && plain.alarms.count == 1 && !plain.isMyRigUnread)
}

@Test(arguments: Fault.allCases) func aPrealertThatCantBeReadIsLeftOut(fault: Fault) async throws {
    let board = try await snapshot(["prealerts": [try fault.spoil("Prealert", "title"), try row("Prealert", ["id": "aircraft:13"])]])
    #expect(board.heardAlerts?.items.map(\.id) == ["aircraft:13"])
    #expect(board.calls.map(\.id) == ["1042"] && board.units.map(\.name) == ["E60"] && board.alarms.map(\.id) == ["5"])
}

@Test(arguments: Fault.allCases) func aUnitThatCantBeReadIsLeftOut(fault: Fault) async throws {
    let board = try await snapshot(["units": [try fault.spoil("Unit", "name"), try row("Unit", ["id": "8", "name": "E61"])]])
    #expect(board.units.map(\.name) == ["E61"] && board.calls.count == 1 && board.alarms.count == 1)
}

@Test(arguments: Fault.allCases) func aCallThatCantBeReadStaysOnTheList(fault: Fault) async throws {
    let board = try await snapshot(["incidents": [try fault.spoil("Incident", "remarks"), try row("Incident", ["id": "1043"])]])
    #expect(board.calls.count == 2 && board.calls[1].remarks == "Smoke from the second floor, occupants out")
    let call = board.calls[0]
    #expect(call.isOpen && call.remarks.hasPrefix("Not all of this call could be read."))
    if fault == .notARow {
        #expect(call.id == "unread-0" && call.kind == "Call" && call.address == "Address not read")
    } else {
        #expect(call.id == "1042" && call.address == "100 Example Ave" && call.isEmergency)
        #expect(call.kind == board.calls[1].kind && call.units == board.calls[1].units)
    }
    #expect(board.units.count == 1 && board.alarms.count == 1)
}

@Test func ofACallsOwnListsWhatCanBeReadIsKept() async throws {
    let units = try #require(try row("Incident")["units"] as? [Any])
    let board = try await snapshot(["incidents": [try row("Incident", ["units": units + [["unit_id": "9"]]])]])
    let call = try #require(board.calls.first)
    #expect(call.units.map(\.name) == ["E60", "E61"] && call.remarks.hasPrefix("Not all of this call could be read."))
}

@Test func aCallWhoseIdAndAddressCantBeReadIsStillThere() async throws {
    let board = try await snapshot(["incidents": [try row("Incident", ["id": 1042, "place": "Example Hall"], without: "address"),
                                                  try row("Incident", without: "id")]])
    #expect(board.calls.map(\.id) == ["1042", "unread-1"] && board.calls.map(\.address) == ["Example Hall", "100 Example Ave"])
}

/// Only what nobody sees was lost: nothing is said of it.
@Test func aCallShortOfAFieldNobodyReadsSaysNothing() async throws {
    let board = try await snapshot(["incidents": [try row("Incident", without: "rev")]])
    #expect(board.calls.first?.remarks == "Smoke from the second floor, occupants out")
}

@Test(arguments: [Fault.missing, .wrongType]) func anAlarmThatCantBeReadStaysRaised(fault: Fault) async throws {
    let board = try await snapshot(["alarms": [try fault.spoil("Alarm", "what")]])
    let alarm = try #require(board.alarms.first)
    #expect(alarm.what == "Alarm that couldn't be read" && alarm.stage == .raised && alarm.isUrgent)
    #expect(alarm.id == "5" && alarm.callID == "1042" && alarm.who == "E60 P1")
    #expect(board.calls.count == 1)
}

@Test func aRowThatNothingSaysIsAnAlarmRaisesNone() async throws {
    let board = try await snapshot(["alarms": [NSNull(), [String: Any](), "mayday", ["who": "E60 P1", "added": 1]]])
    #expect(board.alarms.isEmpty && board.calls.count == 1)
    for one in [["id": "9"], ["state": "open"], ["level": "alarm"], ["what": "mayday"]] {
        let alarms = try await snapshot(["alarms": [one]]).alarms
        #expect(alarms.count == 1 && alarms.first?.isUrgent == true)
    }
}

@Test func aNoForAnAlarmMayBeSaidAsANumber() async throws {
    let board = try await snapshot(["alarms": [try row("Alarm", ["quiet": 1]), try row("Alarm", ["id": 6, "quiet": 0, "drill": 1, "emergency": 0])]])
    #expect(board.alarms.map(\.id) == ["6"] && board.alarms.first?.isDrill == true && board.alarms.first?.what == "Emergency button")
}

@Test func aCallWhoseEmergencyCantBeReadIsNeverAmongTheNotices() async throws {
    let board = try await snapshot(["incidents": [try row("Incident", ["notice": true, "emergency": "yes"]),
                                                  try row("Incident", ["id": "2", "notice": 1], without: "emergency"),
                                                  try row("Incident", ["id": "3", "notice": 1, "emergency": 0]),
                                                  try row("Incident", ["id": "4", "notice": true, "emergency": 1])]])
    #expect(board.calls.map(\.isNotice) == [false, false, true, false] && board.calls[3].isEmergency)
    // (read, so nothing is said to be missing)
    #expect(board.calls[2].remarks == board.calls[3].remarks && !board.calls[3].remarks.hasPrefix("Not all"))
}

@Test func aYesInsideACallsUnitMayBeSaidAsANumber() async throws {
    var units = try #require(try row("Incident")["units"] as? [[String: Any]])
    units[1]["assumed"] = 1
    let call = try #require(try await snapshot(["incidents": [try row("Incident", ["units": units])]]).calls.first)
    #expect(call.units.map(\.name) == ["E60", "E61"] && call.units.last?.isAssumed == true)
    #expect(call.remarks == "Smoke from the second floor, occupants out")
}

@Test func aClosingTimeClosesACallWhoseStatusCantBeRead() async throws {
    let board = try await snapshot(["incidents": [try row("Incident", ["status": 5, "closed_at": 1767225800]),
                                                  try row("Incident", ["id": "2", "status": 5]),
                                                  try row("Incident", ["id": "3", "closed_at": 1767225800], without: "status")]])
    #expect(board.calls.map(\.isOpen) == [false, true, false])
}

@Test func aCallWithNoTimeIsNeverTheNewest() async throws {
    var untimed = try row("Incident", ["id": "1", "emergency": false], without: "created_at")
    let board = try await snapshot(["incidents": [untimed, try row("Incident", ["id": "2", "emergency": false]),
                                                  try row("Incident", ["id": "3", "emergency": false])], "alarms": [Any]()])
    #expect(board.calls.map(\.isTimeUnknown) == [true, false, false])
    let card = try #require(LockedCard.of(board.calls, asOf: board.asOf, answers: [:], alarms: []))
    #expect(card.calls.map(\.id) == ["2", "3"] && card.more == 1)
    let copy = Glance(calls: board.calls, opened: [:], coming: [:], alarms: [], roster: nil, mine: nil, asOf: board.asOf, clockAhead: 30, last: nil)
    #expect(copy.calls.map(\.id) == ["2", "3"] && copy.more == 1)
    #expect(LockedCall(board.calls[0]).opened == 0)
    untimed["status"] = "active"
    let alone = try await snapshot(["incidents": [untimed]])
    #expect(Glance(calls: alone.calls, opened: [:], coming: [:], alarms: [], roster: nil, mine: nil, asOf: alone.asOf, clockAhead: 30, last: nil).calls.first?.opened == 0)
    // (too old for an automation, whenever it was)
    #expect(AutoAnswer.refusal(.toStation, for: board.calls[0], mine: nil) != nil)
}

@Test func whoIsDispatchingStaysWhenItCantBeRead() async throws {
    #expect(try await snapshot(["dispatching": ["mode": 1]]).isDispatchingUnread)
    #expect(try await snapshot([:]).isDispatchingUnread == false)
    #expect(try await snapshot(["dispatching": NSNull()]).isDispatchingUnread == false)
}

@Test func anAlarmKeepsWhatItPlainlySays() async throws {
    let board = try await snapshot(["alarms": [try row("Alarm", ["clear_at": 1767225800, "clear_by": "Chief"], without: "rev"),
                                               try row("Alarm", ["id": "6", "quiet": true], without: "who")]])
    #expect(board.alarms.map(\.id) == ["5"] && board.alarms.first?.stage == .cleared(by: "Chief"))
}

@Test func whatElseStandsBesideTheCallsNeverStopsThem() async throws {
    let board = try await snapshot(["my_rig": ["name": 5], "dispatching": "x", "rig_sharing": 5, "epoch": 5, "rev": NSNull()])
    #expect(board.calls.count == 1 && board.isMyRigUnread && board.myRig == nil && board.rigSharing == nil && board.dispatching == nil)
}

@Test func aLineOfRadioThatCantBeReadKeepsThePrealertsPage() async throws {
    func detail(_ changes: [String: Any]) async throws -> HeardDetail {
        let json = try fixture("PrealertDetail").merging(changes) { $1 }
        return try #require(try await FakeHub(200, JSONSerialization.data(withJSONObject: json)).client().heardAlert("aircraft:12", since: nil)).detail
    }
    let whole = try await detail([:])
    var json: [String: Any] = [:]
    for name in ["transmissions", "facts", "aircraft_words"] {
        json[name] = try #require(try fixture("PrealertDetail")[name] as? [Any]) + [["added": true], "not a row"]
    }
    let spoiled = try await detail(json)
    #expect(spoiled.radio == whole.radio && spoiled.facts == whole.facts && spoiled.aircraft == whole.aircraft && !whole.radio.isEmpty)
}
