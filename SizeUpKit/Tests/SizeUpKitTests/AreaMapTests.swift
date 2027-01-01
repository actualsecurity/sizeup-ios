import Foundation
import SizeUpAPI
import Testing
@testable import SizeUpKit

private let now = Date(timeIntervalSince1970: 1_767_225_800)
private let house = Firehouse(id: "h1", name: "Example Firehouse 1", point: Point(latitude: 10, longitude: 20))
private let second = Firehouse(id: "h2", name: "Example Firehouse 2", point: Point(latitude: 10.02, longitude: 20.02))

private func mapCall(_ id: String = "c1", units: [(String, String)] = [], open: Bool = true, ours: Bool = true, at: (Double, Double)? = (10.01, 20)) throws -> SizeUp {
    var json = try #require(try fixture("IncidentDetail") as? [String: Any])
    json["id"] = id
    json["lat"] = at?.0 ?? NSNull()
    json["lon"] = at?.1 ?? NSNull()
    json["status"] = open ? "open" : "closed"
    json["source"] = ours ? "CAD feed" : "other"
    json["emergency"] = false
    json["notice"] = false
    json["units"] = units.map { ["unit_id": $0.0, "name": "E9\($0.0)", "status": $0.1] }
    return SizeUp(try JSONDecoder().decode(Components.Schemas.IncidentDetail.self, from: JSONSerialization.data(withJSONObject: json)))
}

private func unit(_ id: String, _ state: Rig.State = .available, ours: Bool = true) -> Rig {
    Rig(id: id, name: "E9\(id)", title: "", kind: "engine", status: "Status \(id)", since: nil, state: state, reason: "",
        isSpare: false, callIDs: [], isAssumed: false, isOurs: ours)
}

private func place(_ id: String, _ latitude: Double, live: Bool = true, age: TimeInterval = 5) -> RigPlace {
    RigPlace(id: id, name: "E9\(id)", point: Point(latitude: latitude, longitude: 20), isLive: live,
             at: live ? now - age : nil, isStale: false, heading: live ? 90 : nil)
}

private func map(calls: [SizeUp] = [], units: [Rig] = [], places: [RigPlace] = [], people: [RigPerson] = [], firehouses: [Firehouse] = [house, second]) -> AreaMap {
    AreaMap(calls: calls, units: units, places: places, firehouses: firehouses, people: people, now: now)
}

@Test func onlyOpenCallsWithAPlaceAreOnTheMap() throws {
    let shown = map(calls: [try mapCall("open"), try mapCall("closed", open: false), try mapCall("nowhere", at: nil)])
    #expect(shown.calls.map(\.id) == ["open"])
}

@Test func aRigInQuartersIsListedUnderItsFirehouse() throws {
    let shown = map(units: [unit("1"), unit("2", .outOfService), unit("3")],
                    places: [place("1", 10, live: false), place("2", 10.0001, live: false), place("3", 10.005)])
    #expect(shown.firehouses.map { $0.rigs.map(\.id) } == [["1", "2"], []])
    #expect(shown.firehouses[0].rigs.map(\.isOutOfService) == [false, true])
    #expect(shown.rigs.map(\.id) == ["3"] && shown.rigs[0].sureness == .live && shown.rigs[0].heading == 90)
}

@Test func aRigOnACallIsItsOwnMarkEvenAtTheFirehouse() throws {
    let shown = map(calls: [try mapCall(units: [("1", "ET")])], units: [unit("1", .onCall(.responding))], places: [place("1", 10)])
    #expect(shown.rigs.map(\.call) == ["c1"] && shown.rigs[0].isGoing)
    #expect(shown.firehouses[0].rigs.isEmpty)
}

@Test func anOldPlaceNeverLooksLiveOnTheMap() {
    let shown = map(units: [unit("1"), unit("2")], places: [place("1", 10.005, age: 200), place("2", 10.006, live: false)])
    #expect(shown.rigs.map(\.sureness) == [.stale(minutes: 3), .estimated])
    #expect(shown.rigs.map(\.heading) == [nil, nil])
}

@Test func nothingShownNowhereElseIsOnTheMap() throws {
    let person = { (id: String, call: String) in
        RigPerson(id: id, name: "Casey Example", rig: "E91", call: call, point: Point(latitude: 10, longitude: 20), isStale: false)
    }
    // (one not of ours, one the list of units hasn't got, and a person for a call that isn't open)
    let shown = map(calls: [try mapCall()], units: [unit("1", ours: false)], places: [place("1", 10.005), place("7", 10.006)],
                    people: [person("p", "gone"), person("q", "c1")])
    #expect(shown.rigs.isEmpty && shown.firehouses.allSatisfy(\.rigs.isEmpty))
    #expect(shown.people.map(\.id) == ["q"])
}

@Test func withNoCallOfOursTheViewFitsOurArea() throws {
    var framing = MapFraming()
    framing.see(map(calls: [try mapCall(ours: false, at: (11, 21))]))
    #expect(framing.frame == MapFrame(area: MapArea(south: 10, west: 20, north: 10.02, east: 20.02), turn: 1))
}

@Test func withACallOfOursTheViewFitsItAndTheRigsGoing() throws {
    var framing = MapFraming()
    framing.see(map(calls: [try mapCall(units: [("1", "ET"), ("2", "ET")])], units: [unit("1", .onCall(.responding)), unit("2", .onCall(.responding))],
                    places: [place("1", 10.03), place("2", 12)]))
    let area = try #require(framing.frame).area
    #expect(abs(area.south - 10.01) < 1e-9 && abs(area.north - 10.03) < 1e-9)
}

@Test func aViewThePersonChoseStaysUntilANewCallOfOurs() throws {
    var framing = MapFraming()
    let quiet = map(), one = map(calls: [try mapCall()])
    framing.see(quiet)
    framing.moved()
    framing.see(quiet)
    #expect(framing.frame?.turn == 1)
    framing.see(one)
    #expect(framing.frame?.turn == 2 && !framing.isTheirs)
    framing.moved()
    framing.see(one)
    #expect(framing.frame?.turn == 2)
    framing.back(one)
    #expect(framing.frame?.turn == 3 && !framing.isTheirs)
}

@Test func theViewIsNotMovedByARigThatOnlyMoved() throws {
    var framing = MapFraming()
    let calls = [try mapCall(units: [("1", "ET")])], units = [unit("1", .onCall(.responding))]
    framing.see(map(calls: calls, units: units, places: [place("1", 10.03)]))
    framing.see(map(calls: calls, units: units, places: [place("1", 10.02)]))
    #expect(framing.frame?.turn == 1)
}

@Test func askingForMyPlaceMovesThereAndStays() {
    var framing = MapFraming()
    framing.see(map())
    framing.to(Point(latitude: 11, longitude: 21))
    framing.see(map(firehouses: [house]))
    #expect(framing.frame?.turn == 2 && abs((framing.frame?.area.centre.latitude ?? 0) - 11) < 1e-9)
}

@Test func rigsAtOneSpotStayThereOnTheMapPageToo() throws {
    let call = try mapCall(units: [("1", "OL"), ("2", "OL")])
    let shown = map(calls: [call], units: [unit("1"), unit("2")], places: [place("1", 10.01), place("2", 10.01)])
    #expect(shown.rigs.map { $0.drawn ?? $0.point } == [call.point, call.point].compactMap(\.self))
}
