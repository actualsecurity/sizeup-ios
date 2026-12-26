import Foundation
import SizeUpAPI
import Testing
@testable import SizeUpKit

struct NoticeTests {
    private func event(_ id: String = "1042", changes: [String: Any]) throws -> SizeUp {
        var json = try fixture("Incident")
        json.merge(["id": id].merging(changes) { $1 }) { $1 }
        return SizeUp(try JSONDecoder().decode(Components.Schemas.Incident.self, from: JSONSerialization.data(withJSONObject: json)), asOf: 1000)
    }

    @Test func onlyTheHubSaysWhatIsANoticeAndAnEmergencyNeverIs() throws {
        #expect(try event(changes: ["emergency": false, "notice": true]).isNotice)
        #expect(try !event(changes: ["emergency": true, "notice": true]).isNotice)
        #expect(try !event(changes: ["emergency": false, "notice": false]).isNotice)
        // (an older hub leaves it out, whatever the type: the app never works it out)
        #expect(try !event(changes: ["emergency": false, "type": "NOTIF"]).isNotice)
    }

    @Test func noticesAreListedApartAndTheRestKeepsItsOrder() throws {
        let all = try [event("3", changes: ["emergency": false, "notice": true]), event("2", changes: ["emergency": false]), event("1", changes: ["emergency": true, "notice": true])]
        #expect(all.calls.map(\.id) == ["2", "1"])
        #expect(all.notices.map(\.id) == ["3"])
    }

    @Test func aNewNoticeHasItsOwnRowAndIsNotInTheLine() throws {
        var new = try event("1", changes: ["notice": true, "emergency": false])
        new.isNewNotice = true
        let read = try event("2", changes: ["notice": true, "emergency": false])
        #expect([new, read].newNotices.map(\.id) == ["1"])
        #expect([new, read].notices.map(\.id) == ["2"])
        #expect([new, read].calls.isEmpty)
    }
}
