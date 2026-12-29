import Foundation
import SizeUpAPI
import Testing
@testable import SizeUpKit

/// Street notices: those on this street for everyone, those on the way only for a person on a rig that goes by them.
struct RouteNoticeTests {
    private let here: [String: Any] = ["incident_id": "7", "title": "Road closed until 18:00, Example St at Sample Rd", "until_at": 5000,
                                       "open_ended": false, "why": "street", "place": "Example St at Sample Rd"]
    private func way(_ id: String, units: [String], title: String = "Water main work") -> [String: Any] {
        ["incident_id": id, "title": title, "until_at": NSNull(), "open_ended": true, "units": units]
    }

    private func json(here: [Any], way: [Any], changes: [String: Any] = [:]) throws -> [String: Any] {
        var json = try fixture("Incident")
        json.merge(["emergency": false, "status": "active", "notice": false, "place_notices": here, "route_notices": way]) { $1 }
        return json.merging(changes) { $1 }
    }

    private func call(here: [Any] = [], way: [Any] = [], changes: [String: Any] = [:]) throws -> SizeUp {
        let data = try JSONSerialization.data(withJSONObject: json(here: here, way: way, changes: changes))
        return SizeUp(try JSONDecoder().decode(Components.Schemas.Incident.self, from: data), asOf: 1000)
    }

    @Test func thoseOnTheWayAreForTheirRigsOnly() throws {
        let call = try call(here: [here], way: [way("8", units: ["E99", "L99"]), way("9", units: ["L99"])])
        #expect(call.notices(onRig: nil).map(\.id) == ["7"])
        #expect(call.notices(onRig: "E99").map(\.id) == ["7", "8"])
        #expect(call.notices(onRig: "L99").map(\.id) == ["7", "8", "9"])
        #expect(call.notices(onRig: "U99").map(\.id) == ["7"])
    }

    @Test func thePlaceIsSaidApartFromTheTitle() throws {
        let notice = try #require(try call(here: [here]).placeNotices.first)
        #expect(notice.standing.title == "Road closed until 18:00")
        #expect(notice.place == "Example St at Sample Rd")
        let building = ["incident_id": "7", "title": "Alarm offline", "until_at": NSNull(), "open_ended": true, "place": ""] as [String: Any]
        #expect(try call(here: [building]).placeNotices.first?.place == nil)
    }

    @Test func oneOnTheWaySaysSoAndOneOnTheStreetDoesnt() throws {
        var placed = way("8", units: ["E99"])
        placed["place"] = "Test Rd at Sample Ct"
        // (one in both lists stays the street's)
        let call = try call(here: [here], way: [way("7", units: ["E99"]), placed, way("9", units: ["E99"])])
        #expect(call.notices(onRig: "E99").map(\.placeLine) == ["Example St at Sample Rd", "On the way · Test Rd at Sample Ct", "On the way"])
        let building = ["incident_id": "6", "title": "Alarm offline", "until_at": NSNull(), "open_ended": true] as [String: Any]
        #expect(try self.call(here: [building]).notices(onRig: "E99").map(\.placeLine) == [nil])
    }

    @Test func noNoticeIsShownTwiceAndAWordNotKnownStillShows() throws {
        var odd = here
        odd["why"] = "something new"
        let call = try call(here: [odd, odd], way: [way("7", units: ["E99"]), way("8", units: ["E99"]), way("8", units: ["E99"])])
        #expect(call.notices(onRig: "E99").map(\.id) == ["7", "8"])
    }

    @Test func aClosedCallAndANoticeHaveNone() throws {
        for changes in [["status": "closed"], ["notice": true]] as [[String: Any]] {
            #expect(try call(here: [here], way: [way("8", units: ["E99"])], changes: changes).notices(onRig: "E99").isEmpty)
        }
    }

    @Test func oneThatCantBeReadIsLeftOutAndCostsNothingElse() async throws {
        let way: [Any] = [["incident_id": "8"], "nonsense", self.way("9", units: ["E99"])]
        // (as a call's own page reads it, and as the list does)
        #expect(try call(here: [["title": 3], here], way: way).notices(onRig: "E99").map(\.id) == ["7", "9"])
        let snapshot: [String: Any] = ["incidents": [try json(here: [here], way: way)], "units": [Any](), "alarms": [Any](),
                                       "server_time": 1000, "epoch": NSNull(), "rev": "0a1b2c3d4e5f6a7b"]
        let board = try await FakeHub(200, JSONSerialization.data(withJSONObject: snapshot)).client().board()
        let row = try #require(board.calls.first)
        #expect(row.notices(onRig: "E99").map(\.id) == ["7", "9"])
        #expect(row.remarks == (try fixture("Incident")["remarks"] as? String))
    }
}

/// Which rig's way a person is told of.
@MainActor struct NoticeRigTests {
    private let crew = Crew(hub: nil, store: nil, phone: .none, settling: .zero, spacing: .zero)

    private func board() throws -> [Rig] {
        let row = try fixture("Unit").merging(["id": "5", "name": "L99"]) { $1 }
        return Rig.board([try JSONDecoder().decode(Components.Schemas.Unit.self, from: JSONSerialization.data(withJSONObject: row))])
    }

    private func tie(choiceFor call: String? = nil) -> MyRig {
        var rig = MyRig(unit: "E99", isShared: false, isThisPhone: nil, reason: "")
        (rig.isChoice, rig.call) = (call != nil, call)
        return rig
    }

    @Test func theRigPickedForThisCallElseTheOneTheyAreTiedTo() throws {
        let units = try board()
        #expect(crew.rig(for: "1", tied: nil, units: units) == nil)
        #expect(crew.rig(for: "1", tied: tie(), units: units) == "E99")
        crew.say(.answer(.toStation, call: "1", getting: .init(place: nil, rig: "5")))
        #expect(crew.rig(for: "1", tied: tie(), units: units) == "L99")
        #expect(crew.rig(for: "1", tied: nil, units: units) == "L99")
        // (for that call only)
        #expect(crew.rig(for: "2", tied: nil, units: units) == nil)
        // Dropped: at once, with nothing read.
        crew.say(.answer(.notComing, call: "1"))
        #expect(crew.rig(for: "1", tied: nil, units: units) == nil)
        #expect(crew.rig(for: "1", tied: tie(), units: units) == "E99")
    }

    @Test func aPickTheHubToldOfCountsForItsOwnCallUntilSaidOtherwise() throws {
        #expect(crew.rig(for: "1", tied: tie(choiceFor: "1"), units: []) == "E99")
        #expect(crew.rig(for: "2", tied: tie(choiceFor: "1"), units: []) == nil)
        crew.say(.answer(.toScene, call: "1"))
        #expect(crew.rig(for: "1", tied: tie(choiceFor: "1"), units: []) == nil)
    }
}
