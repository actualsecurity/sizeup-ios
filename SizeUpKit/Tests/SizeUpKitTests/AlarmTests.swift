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
    #expect(try !alarm(["level": "notice", "state": "notice"]).isUrgent)
    #expect(try alarm(["state": "a new state"]).isUrgent)            // (what this version doesn't know is never hushed)
}

@Test func aRealMaydayComesFirstHoweverManyAreNewer() throws {
    let alarms = try [
        alarm(["id": "drill", "what": "mayday", "drill": true, "at": 90.0]),
        alarm(["id": "aircraft", "what": "aircraft emergency", "source": "adsb", "at": 80.0]),
        alarm(["id": "button", "at": 70.0]), alarm(["id": "older button", "at": 60.0]), alarm(["id": "seen button", "at": 65.0, "ack_at": 66.0]),
        alarm(["id": "seen mayday", "what": "mayday", "at": 5.0, "ack_at": 6.0]), alarm(["id": "both", "what": "emergency button (MDC) + mayday", "at": 2.0]), alarm(["id": "mayday", "what": "firefighter down", "at": 1.0]),
    ]
    #expect(Alarm.inOrder(alarms).map(\.id) == ["both", "mayday", "button", "older button", "aircraft", "seen mayday", "seen button", "drill"])
}

@Test func anAircraftThatStoppedSendingItsCodeIsOver() throws {
    let aircraft: [String: Any] = ["source": "adsb", "what": "aircraft emergency"]
    let ended = try alarm(aircraft.merging(["ack_at": 1.0, "ack_by": "ADS-B: squawk ended"]) { $1 })
    #expect(ended.stage == .ended && !ended.isUrgent && ended.kind == .aircraft)
    #expect(try !alarm(aircraft.merging(["ack_at": 1.0, "ack_by": "Casey"]) { $1 }).isUrgent)
    #expect(try alarm(aircraft).isUrgent)
}

@Test func radioReadsNewestFirstWithoutTheWordlessOnes() throws {
    func line(_ id: String, _ at: Double, _ text: String, emergency: Bool = false) -> [String: Any] {
        ["id": id, "at": at, "channel": "FG1", "text": text, "unit": "E60", "emergency": emergency, "has_audio": true,
         "duration_s": 4.2, "channel_key": "fm:FG1", "voice_at_s": 0.4]
    }
    let call = try call(["radio": [line("1", 1, "On scene"), line("2", 2, ""), line("3", 3, "", emergency: true), line("4", 4, "Water on")]])
    #expect(call.radio.map(\.id) == ["4", "3", "1"])
}
