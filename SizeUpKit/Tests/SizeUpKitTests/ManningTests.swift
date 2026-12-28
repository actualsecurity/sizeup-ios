import Foundation
import Testing
@testable import SizeUpAPI
@testable import SizeUpKit

private var driver: [String: Any] { ["id": "7", "name": "Alex Sample", "callsign": "", "rank": ["id": "lieutenant", "short": "LT", "name": "Lieutenant"]] }

/// The spec's own example unit, free, with this said of who there is for it.
private func unit(_ manning: [String: Any]?, _ changes: [String: Any] = [:]) throws -> [String: Any] {
    var json = try fixture("Unit").merging(["incident_ids": [], "out_of_service": "", "status": "AV", "state": "available", "board": "main"]) { $1 }.merging(changes) { $1 }
    json["manning"] = manning
    return json
}

private func rig(_ manning: [String: Any]?, _ changes: [String: Any] = [:]) throws -> Rig {
    let data = try JSONSerialization.data(withJSONObject: try unit(manning, changes))
    return Rig(try JSONDecoder().decode(Components.Schemas.Unit.self, from: data), names: .bundled)
}

@Test func whoThereIsForARigIsReadAsTheSpecSaysIt() throws {
    let manned = try #require(try rig(try fixture("Manning")).manning)
    #expect(manned.state == .manned && manned.by.map(\.name) == ["Alex Sample"] && manned.crew == 3 && manned.inArea == 2)
    #expect(manned.coming.isEmpty && manned.crewOnTheWay == 0)
    let coming = try #require(try rig(["state": "coming", "coming": [["person": driver, "at": 100, "eta_at": 400], ["person": driver, "at": 200]], "crew_coming": 1]).manning)
    #expect(coming.state == .driverComing && coming.coming.map(\.eta) == [Date(timeIntervalSince1970: 400), nil] && coming.crewOnTheWay == 1)
    #expect(coming.coming.first?.member.titles.map(\.short) == ["LT"])
    #expect(try rig(["state": "could_be", "area": 1]).manning?.state == .couldBe)
    #expect(try rig(["state": "crew_coming", "crew_coming": 2]).manning?.state == .crewComing)
}

@Test func nothingKnownAndAWordFromLaterSayNothing() throws {
    #expect(try rig(nil).manning == nil)
    #expect(try rig(["state": "something new", "crew": 2]).manning == nil)
}

@Test func whoThereIsNeverChangesWhatARigIsDoing() throws {
    let states: [[String: Any]] = [["status": "AV"], ["status": "UNMANNED", "state": "out_of_service"], ["status": "DP", "state": "dispatched", "incident_ids": ["7"]]]
    for changes in states {
        let without = try rig(nil, changes), with = try rig(["state": "manned", "by": [driver]], changes)
        #expect(with.state == without.state && with.status == without.status && with.manning != nil)
    }
}

@Test func theUnitsAreReadAlone() async throws {
    let page: [String: Any] = ["items": [try unit(["state": "could_be", "area": 1])], "next": NSNull(), "server_time": 1767225800.0, "rev": "5d4c3b2a19080706"]
    let fake = FakeHub(200, try JSONSerialization.data(withJSONObject: page))
    let read = try #require(try await fake.client().units(since: "\"0a\""))
    #expect(read.units.map(\.manning?.state) == [.couldBe] && read.asOf == Date(timeIntervalSince1970: 1767225800))
    let asked = try #require(await fake.asked)
    #expect(asked.path == "/api/v1/units?limit=500")
    // (as it came, or the hub never says that nothing is new)
    #expect(asked.headerFields[.ifNoneMatch] == "\"0a\"")
    #expect(try await FakeHub(304).client().units(since: "\"0a\"") == nil)
}
