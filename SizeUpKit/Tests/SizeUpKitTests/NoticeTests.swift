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
}

struct StandingTests {
    private func event(changes: [String: Any]) throws -> SizeUp {
        var json = try fixture("Incident")
        for key in ["notice_info", "place_notices"] { json[key] = nil }
        json.merge(["emergency": false, "status": "active"]) { $1 }
        json.merge(changes) { $1 }
        return SizeUp(try JSONDecoder().decode(Components.Schemas.Incident.self, from: JSONSerialization.data(withJSONObject: json)), asOf: 1000)
    }

    private let info: [String: Any] = ["what": "Alarm offline", "title": "Alarm offline until 18:00", "until_at": 5000, "open_ended": false]
    private let atPlace: [[String: Any]] = [["incident_id": "7", "title": "Alarm offline", "until_at": NSNull(), "open_ended": true]]

    @Test func onlyANoticeSaysUntilWhenAndOnlyACallNamesTheNoticesThere() throws {
        let notice = try event(changes: ["notice": true, "notice_info": info, "place_notices": atPlace])
        #expect(notice.standing == Standing(title: "Alarm offline until 18:00", until: Date(timeIntervalSince1970: 5000)))
        #expect(notice.placeNotices.isEmpty)
        let call = try event(changes: ["notice": false, "notice_info": info, "place_notices": atPlace])
        #expect(call.standing == nil)
        #expect(call.placeNotices == [PlaceNotice(id: "7", standing: Standing(title: "Alarm offline", until: nil))])
        #expect(try event(changes: ["notice": false, "status": "closed", "place_notices": atPlace]).placeNotices.isEmpty)
    }

    @Test func anOlderHubSaysNeither() throws {
        let notice = try event(changes: ["notice": true])
        #expect(notice.isNotice && notice.standing == nil && notice.placeNotices.isEmpty)
    }

    @Test func aClosedRoadHasNoBuildingAndMayHaveNowhereToGo() throws {
        let road = try event(changes: ["notice": true, "address": "Example Ave", "cross_street": "Sample St", "place": "", "lat": NSNull(), "lon": NSNull(),
                                       "notice_info": ["what": "Road closed", "title": "Road closed", "until_at": NSNull(), "open_ended": true]])
        #expect(road.standing?.title == "Road closed")
        #expect(!road.hasBuilding && road.point == nil)
        #expect(try !event(changes: ["address": "1st St & Sample St", "place": ""]).hasBuilding)
        for address in ["100 Example Ave", "12A Example Ave", "10-12 Example Ave", "12 1/2 Example Ave"] {
            #expect(try event(changes: ["address": address, "place": ""]).hasBuilding, "\(address)")
        }
        #expect(try event(changes: ["address": "Example Ave", "place": "Example School"]).hasBuilding)
    }

    @Test func timeLeftIsNeverNegative() {
        let until = Date(timeIntervalSince1970: 5000), standing = Standing(title: "", until: until)
        #expect(standing.end(now: until - 90) == .left(until: until, minutes: 2))
        #expect(standing.end(now: until - 1) == .left(until: until, minutes: 1))
        #expect(standing.end(now: until) == .due(until))
        #expect(standing.end(now: until + 3600) == .due(until))
        #expect(Standing(title: "", until: nil).end(now: until) == .open)
    }

    @Test func onlyOurRigsThatWentAreShownOnANotice() throws {
        func rig(_ changes: [String: Any]) throws -> Rig {
            var json: [String: Any] = ["id": "1", "name": "E60", "kind": "engine", "title": "", "station": "", "department": "", "board": "main", "response": "fire",
                                       "status": "", "status_at": NSNull(), "out_of_service": "", "spare": false, "mutual_aid": false, "incident_ids": [String](),
                                       "incident_number": NSNull(), "rev": "1"]
            json.merge(changes) { $1 }
            return Rig(try JSONDecoder().decode(Components.Schemas.Unit.self, from: JSONSerialization.data(withJSONObject: json)), names: .bundled)
        }
        func on(_ changes: [String: Any]) throws -> SizeUp {
            try event(changes: ["units": [["unit_id": "1", "name": "E60", "status": "ER"].merging(changes) { $1 }]])
        }
        #expect(try on([:]).ours(of: [rig([:])]).map(\.name) == ["E60"])
        #expect(try on(["assumed": true]).ours(of: [rig([:])]).isEmpty)
        #expect(try on(["cleared_at": 900]).ours(of: [rig([:])]).isEmpty)
        #expect(try on([:]).ours(of: [rig(["board": "other"])]).isEmpty)
        #expect(try on([:]).ours(of: [rig(["name": "DPT239"])]).isEmpty)
        #expect(try on([:]).ours(of: []).isEmpty)
    }
}
