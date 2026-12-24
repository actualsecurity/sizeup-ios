import Foundation
import Testing
@testable import SizeUpAPI
@testable import SizeUpKit

/// The spec's own example alarm, with some of its fields replaced.
private func alarm(_ changes: [String: Any] = [:]) throws -> Alarm {
    let json = try fixture("Alarm").merging(changes) { $1 }
    return Alarm(try JSONDecoder().decode(Components.Schemas.Alarm.self, from: JSONSerialization.data(withJSONObject: json)))
}

@Test func theSpecsExampleAlarmIsUrgent() throws {
    let alarm = try alarm()
    #expect(alarm.what == "Emergency button" && alarm.who == "E60 P1" && alarm.channel == "FG1" && alarm.callID == "1042")
    #expect(alarm.stage == .raised && alarm.isUrgent && !alarm.isDrill)
}

@Test func anAcknowledgedMaydayIsStillUrgentUntilTheAllClear() throws {
    #expect(try alarm(["state": "recent", "ack_at": 1.0, "ack_by": "Casey"]).stage == .acknowledged(by: "Casey"))
    #expect(try alarm(["state": "recent", "ack_at": 1.0, "ack_by": "Casey"]).isUrgent)
    #expect(try !alarm(["state": "recent", "ack_at": 1.0, "clear_at": 2.0]).isUrgent)
}

@Test func someoneElsesEmergencyIsANotice() throws {
    #expect(try !alarm(["quiet": true]).isUrgent)
    #expect(try !alarm(["level": "notice", "state": "notice"]).isUrgent)
    #expect(try alarm(["state": "a new state"]).isUrgent)            // (what this version doesn't know is never hushed)
}

@Test func unacknowledgedAlarmsComeFirst() throws {
    let alarms = try [alarm(["id": "old", "at": 10.0]), alarm(["id": "seen", "at": 30.0, "ack_at": 31.0]), alarm(["id": "new", "at": 20.0])]
    #expect(Alarm.inOrder(alarms).map(\.id) == ["new", "old", "seen"])
}

@Test func radioReadsNewestFirstWithoutTheWordlessOnes() throws {
    func line(_ id: String, _ at: Double, _ text: String, emergency: Bool = false) -> [String: Any] {
        ["id": id, "at": at, "channel": "FG1", "text": text, "unit": "E60", "emergency": emergency, "has_audio": true]
    }
    let call = try call(["radio": [line("1", 1, "On scene"), line("2", 2, ""), line("3", 3, "", emergency: true), line("4", 4, "Water on")]])
    #expect(call.radio.map(\.id) == ["4", "3", "1"])
}
