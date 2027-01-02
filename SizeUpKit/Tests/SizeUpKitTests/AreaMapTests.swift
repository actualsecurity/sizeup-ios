import Foundation
import SizeUpAPI
import Testing
@testable import SizeUpKit

private let now = Date(timeIntervalSince1970: 1_767_225_800)
private let house = Firehouse(id: "h1", name: "Example Firehouse 1", point: Point(latitude: 10, longitude: 20))
private let second = Firehouse(id: "h2", name: "Example Firehouse 2", point: Point(latitude: 10.02, longitude: 20.02))

private func mapCall(_ id: String = "c1", units: [(String, String)] = [], open: Bool = true, ours: Bool = true, at: (Double, Double)? = (10.01, 20), unconfirmed: Bool = false) throws -> SizeUp {
    var json = try #require(try fixture("IncidentDetail") as? [String: Any])
    json["id"] = id
    json["lat"] = at?.0 ?? NSNull()
    json["lon"] = at?.1 ?? NSNull()
    json["status"] = open ? "open" : "closed"
    json["source"] = ours ? "CAD feed" : "other"
    json["emergency"] = false
    json["notice"] = false
    json["units"] = units.map { ["unit_id": $0.0, "name": "E9\($0.0)", "status": $0.1, "unconfirmed": unconfirmed] }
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

/// No rig is ever set around a call: those with no live place there are at its one point, on both maps.
@Test func rigsWithNoLivePlaceAtACallShareOnePoint() throws {
    let call = try mapCall(units: [("1", "DP"), ("2", "DP"), ("3", "DP")])
    let places = ["1", "2", "3"].map { place($0, 10.01, live: false) }
    let shown = map(calls: [call], units: [unit("1"), unit("2"), unit("3")], places: places)
    #expect(shown.rigs.count == 3 && Set(shown.rigs.map { $0.drawn ?? $0.point }) == [Point(latitude: 10.01, longitude: 20)])
    // (on the call's own map one mark with their codes)
    let marks = RigMark.marks(of: places, on: call, now: now)
    #expect(marks.count == 1 && marks[0].names == ["E91", "E92", "E93"] && marks[0].drawn == marks[0].point)
}

@Test func theRigsInQuartersKeepTheDepartmentsOrder() throws {
    // (the list of units is in the department's order: the out of service one is not moved to the end)
    let units = [unit("3"), unit("1", .outOfService), unit("2")]
    let places = ["1", "2", "3"].map { place($0, house.point.latitude) }
    let quartered = try #require(map(units: units, places: places, firehouses: [house]).firehouses.first)
    #expect(quartered.rigs.map(\.id) == ["3", "1", "2"] && quartered.out == nil)
}

@Test func theSignCountsOnlyRigsThatCanBeSentAndSaysBoth() throws {
    func station(_ states: [Rig.State]) throws -> AreaMap.Station {
        let units = states.enumerated().map { unit("\($0.offset)", $0.element) }
        let places = units.map { place($0.id, house.point.latitude) }
        return try #require(map(units: units, places: places, firehouses: [house]).firehouses.first)
    }
    let three = try station([.available, .available, .outOfService, .available])
    #expect(three.ready == 3 && three.rigs.count == 4 && three.counts == "3 rigs in quarters, 1 out of service")
    let one = try station([.available])
    #expect(one.ready == 1 && one.counts == "1 rig in quarters")
    let none = try station([.outOfService])
    #expect(none.ready == 0 && none.counts == "No rigs to send, 1 out of service")
    #expect(try station([]).counts.isEmpty)
    // (rows only on a tap, until the switch says otherwise)
    #expect(MapLookFile.shared.rigsInQuarters == .onTap)
    #expect(!three.hasRow(isPicked: false, .onTap) && three.hasRow(isPicked: true, .onTap) && three.hasRow(isPicked: false, .always))
    #expect(try !station([]).hasRow(isPicked: true, .always))
}

@Test func theRigsCardDoesNotShowAWorkedOutStatusAsFirm() throws {
    let call = try mapCall(units: [("1", "OL")])
    var rig = try #require(map(calls: [call], units: [unit("1")], places: [place("1", 10.01)]).rigs.first)
    #expect(!rig.isUnconfirmed && rig.said == rig.status)
    let unsure = try mapCall(units: [("1", "OL")], unconfirmed: true)
    rig = try #require(map(calls: [unsure], units: [unit("1", .onCall(.responding))], places: [place("1", 10.01)]).rigs.first)
    #expect(rig.isUnconfirmed && rig.said.hasSuffix(rig.status.isEmpty ? "" : " · not confirmed"))
}

private let home = Firehouse(id: "home", name: "Example Firehouse 3", point: Point(latitude: 10, longitude: 20), units: ["1", "2"])
private let away = Firehouse(id: "away", name: "Example Firehouse 4", point: Point(latitude: 10.02, longitude: 20), units: ["9"])

/// Sent rigs are never lost: each has exactly one place where it is seen and opened, its own mark (or the one it is
/// stacked in) or the codes beside its own firehouse.
@Test func everyRigOnACallHasExactlyOnePlaceOnTheMap() throws {
    let places: [(String, Double)] = [("own house", 10), ("another house", 10.02), ("road", 10.005), ("scene", 10.01)]
    let ages: [(live: Bool, age: TimeInterval)] = [(true, 5), (true, 900), (false, 5)]
    for progress in ["DP", "ET", "OL", "AQ"] {
        for (what, latitude) in places {
            for (live, age) in ages {
                let call = try mapCall(units: [("1", progress), ("2", progress)])
                let here = ["1", "2"].map { place($0, latitude, live: live, age: age) }
                let units = [unit("1", .onCall(.responding)), unit("2", .onCall(.responding))]
                let shown = map(calls: [call], units: units, places: here, firehouses: [home, away])
                let told: Comment = "\(progress), \(what), live \(live), age \(age)"
                #expect(shown.rigs.map(\.id) == ["1", "2"], told)
                #expect(shown.firehouses.allSatisfy { $0.rigs.isEmpty }, told)
                for rig in shown.rigs {
                    // (beside a sign only with no live place, at its own house, still to get there)
                    let isWritten = !live && what == "own house" && (progress == "DP" || progress == "ET")
                    #expect(rig.house == (isWritten ? home.id : nil), told)
                    if let house = rig.house { #expect(shown.sent(from: house).map(\.id).contains(rig.id), told) }
                }
            }
        }
    }
    // (a sign with codes is never put away under another, nor another under it)
    var sign = MapStacks.spot("sign", .firehouse, x: 0, y: 0)
    sign.isAlone = true
    let all = MapStacks.of([MapStacks.spot("hazard", .sitePoint, isHazard: true, x: 0, y: 0), sign, MapStacks.spot("point", .sitePoint, x: 0, y: 0)])
    #expect(all.contains(["sign"]) && all.count == 2)
}

@Test func aRigThatIsDrivingIsNotInQuartersAndOnlyItsOwnOrTheOneItStandsAtTakesItIn() throws {
    var driving = place("1", 10)
    driving.isRun = true
    let shown = map(units: [unit("1")], places: [driving], firehouses: [home])
    #expect(shown.rigs.map(\.id) == ["1"] && shown.firehouses.first?.rigs.isEmpty == true)
    let standing = map(units: [unit("1")], places: [place("1", 10.02)], firehouses: [home, away])
    #expect(standing.rigs.isEmpty && standing.firehouses.last?.rigs.map(\.id) == ["1"])
}

@Test func notConfirmedIsSaidWhereverAWorkedOutStatusIs() throws {
    let call = try mapCall(units: [("1", "DP")], unconfirmed: true)
    let rig = try #require(map(calls: [call], units: [unit("1", .onCall(.dispatched))], places: [place("1", 10, live: false)],
                               firehouses: [home]).sent(from: home.id).first)
    #expect(rig.said == "Status 1 · not confirmed" && rig.namedSaid == "E91 · Status 1 · not confirmed")
}

@Test func aClosureOnACallsMapSaysWhatTheListDoes() throws {
    let road = try #require(try MapRoads(json: Data("""
    {"closures": [{"id": "a", "closure": "full", "text": "Water main work", "road": "Example Ave", "on_map": "shape",
      "cross_from": "First St", "cross_to": "Second St", "lat": 10, "lon": 20,
      "geometry": {"type": "LineString", "coordinates": [[20, 10], [20.001, 10]]}}]}
    """.utf8)).shown(at: now).drawn.first)
    let closure = MapClosure(road, until: "Until 15:00", age: "As of 14:00")
    #expect(closure.isFull && closure.words == "Closed · Water main work · First St – Second St · Until 15:00 · As of 14:00")
}

@Test func onlyLiveAtTheSceneOrEstimatedAtOneSpotMakeOneMarkAndAnOldPlaceNever() {
    func stacks(_ stands: [MapStacks.RigStand], isOnScene: Bool = true) -> [[String]] {
        MapStacks.of(stands.enumerated().map { MapStacks.rig("\($0.offset)", $0.element, isOnScene: isOnScene, isOut: false, x: 0, y: 0) })
    }
    #expect(stacks([.live, .live]) == [["0", "1"]] && stacks([.estimated, .estimated], isOnScene: false) == [["0", "1"]])
    for apart in [[MapStacks.RigStand.old, .old], [.old, .live], [.old, .estimated], [.live, .estimated]] {
        #expect(stacks(apart).map(\.count) == [1, 1], "\(apart)")
    }
    // (still on the way: a moving one never joins)
    #expect(stacks([.live, .live], isOnScene: false).map(\.count) == [1, 1])
}

struct BaysTests {
    private func rig(_ name: String) -> Bays.Rig { Bays.Rig(id: name, width: 10, length: 30) }

    @Test func theyStandSideBySideInFrontOfTheSignInTheOrderGiven() {
        let rigs = ["E2", "L1", "E1", "E10"].map(rig)
        let south = Bays.place(rigs, heading: 180, clear: 20)
        // (one line in front of the sign, none over it, read from left to right)
        #expect(Set(south.values.map { $0.y.rounded() }) == [35])
        #expect(["E2", "L1", "E1", "E10"].map { south[$0]!.x.rounded() } == [-21, -7, 7, 21])
        let east = Bays.place(rigs, heading: 90, clear: 20)
        #expect(Set(east.values.map { $0.x.rounded() }) == [35])
        #expect(["E2", "L1", "E1", "E10"].map { east[$0]!.y.rounded() } == [-21, -7, 7, 21])
    }

    @Test func notKnownWhichWayTheyPointNorthAndElevenStayInOneRow() {
        let rigs = (1...11).map { rig("E\($0)") }
        let spots = Bays.place(rigs, heading: nil, clear: 20)
        #expect(Set(spots.values.map { $0.y.rounded() }) == [-35])
        #expect((1...10).allSatisfy { spots["E\($0)"]!.x < spots["E\($0 + 1)"]!.x })
    }
}
