import Foundation
import SizeUpAPI
import Testing
@testable import SizeUpKit

private let now = Date(timeIntervalSince1970: 1_767_225_800)

private func call() throws -> SizeUp {
    var json = try #require(try fixture("IncidentDetail") as? [String: Any])
    let unit = { (id: String, status: String) in ["unit_id": id, "name": "E9\(id)", "status": status] as [String: Any] }
    json["lat"] = 10.0
    json["lon"] = 20.0
    json["units"] = [unit("1", "ET"), unit("2", "DP"), unit("3", "DP"), unit("4", "OL")]
    return SizeUp(try JSONDecoder().decode(Components.Schemas.IncidentDetail.self, from: JSONSerialization.data(withJSONObject: json)))
}

private func place(_ id: String, north: Double, live: Bool = true, age: TimeInterval = 5, stale: Bool = false) -> RigPlace {
    RigPlace(id: id, name: "E9\(id)", point: Point(latitude: 10 + north, longitude: 20), isLive: live, at: live ? now - age : nil, isStale: stale, heading: live ? 90 : nil)
}

@Test func onlyTheCallsRigsAreMarkedTheNearestFirst() throws {
    let marks = RigMark.marks(of: [place("1", north: 0.02), place("4", north: 0.001), place("9", north: 0)], on: try call(), now: now)
    #expect(marks.map(\.names) == [["E94"], ["E91"]])
    #expect(marks.map(\.isComing) == [false, true])
    #expect(marks[1].sureness == .live && marks[1].heading == 90 && abs(marks[1].away - 2226) < 5)
}

@Test func anOldLivePlaceSaysHowOld() throws {
    let marks = RigMark.marks(of: [place("1", north: 0.02, age: 200)], on: try call(), now: now)
    #expect(marks.first?.sureness == .stale(minutes: 3) && marks.first?.heading == nil)
    #expect(RigMark.marks(of: [place("1", north: 0.02, age: 30, stale: true)], on: try call(), now: now).first?.sureness == .stale(minutes: 1))
}

@Test func rigsEstimatedAtOneSpotShareAMark() throws {
    let marks = RigMark.marks(of: [place("3", north: 0.01, live: false), place("2", north: 0.01, live: false)], on: try call(), now: now)
    #expect(marks.count == 1 && marks[0].names == ["E92", "E93"] && marks[0].sureness == .estimated && marks[0].isComing)
}

@Test func thePlacesAreReadAsTheSpecSaysThem() async throws {
    let fake = FakeHub(200, try JSONSerialization.data(withJSONObject: fixture("RigPlaces")))
    let read = try #require(try await fake.client().rigs(since: nil))
    #expect(read.places.map(\.name) == ["E99", "L99"] && read.places.map(\.isLive) == [true, false])
    #expect(await fake.asked?.path == "/api/v1/rigs")
    #expect(try await FakeHub(304).client().rigs(since: "x") == nil)
}

@Test func aHubWithoutRigsSaysSoAndNothingMore() async {
    await #expect(throws: HubFailure.notServed) {
        try await FakeHub(404, Data(#"{"error": {"code": "not_found", "message": "x"}}"#.utf8)).client().rigs(since: nil)
    }
}

/// The hub's `spot` is for drawing only: distances and everything else stay with the reported place.
@Test func aRigIsDrawnAtItsSpotAndMeasuredFromItsPlace() throws {
    var rig = place("1", north: 0.02)
    rig.isRun = true
    rig.spot = DrawnSpot(point: Point(latitude: 10.021, longitude: 20.001), heading: 45)
    let mark = try #require(RigMark.marks(of: [rig], on: try call(), now: now).first)
    #expect(mark.drawn == rig.spot?.point && mark.point == rig.point && abs(mark.away - 2226) < 5)
    #expect(mark.isRun && mark.heading == 45)
    let plain = try #require(RigMark.marks(of: [place("1", north: 0.02)], on: try call(), now: now).first)
    #expect(plain.drawn == plain.point && !plain.isRun && plain.heading == 90)
}

@Test func aRigWithoutAHeadingStandsAlongTheStreetItIsDrawnOn() throws {
    var rig = RigPlace(id: "1", name: "E91", point: Point(latitude: 10.02, longitude: 20), isLive: true, at: now, isStale: false, heading: nil)
    #expect(try #require(RigMark.marks(of: [rig], on: try call(), now: now).first).heading == nil)
    rig.spot = DrawnSpot(point: rig.point, heading: 45)
    #expect(try #require(RigMark.marks(of: [rig], on: try call(), now: now).first).heading == 45)
}

@Test func anOldPlaceIsNeverRedAndAnEstimateNeither() throws {
    var old = place("1", north: 0.02, age: 200), guess = place("2", north: 0.01, live: false)
    (old.isRun, guess.isRun) = (true, true)
    #expect(RigMark.marks(of: [old, guess], on: try call(), now: now).map(\.isRun) == [false, false])
}

@Test func runAndSpotAreReadFromTheHubAndAnOlderHubHasNeither() async throws {
    let fake = FakeHub(200, try JSONSerialization.data(withJSONObject: fixture("RigPlaces")))
    let read = try #require(try await fake.client().rigs(since: nil))
    let spot = try #require(read.places[0].spot)
    #expect(read.places[0].isRun && spot.point == Point(latitude: 0.0011, longitude: 0.0031) && spot.heading == 90)
    #expect(spot.ahead.count > 1)
    #expect(read.places[0].point == Point(latitude: 0.001, longitude: 0.003))
    #expect(!read.places[1].isRun && read.places[1].spot == nil)
}

/// A rig's mark is where the rig is, however many rigs and whatever else are there with it.
@Test func aRigIsDrawnWhereItIsWhateverIsNearIt() throws {
    let call = try call()
    let marks = RigMark.marks(of: ["1", "2", "3"].map { place($0, north: 0) }, on: call, now: now)
    #expect(marks.count == 3 && marks.allSatisfy { $0.drawn == call.point })
    let alone = RigMark.marks(of: [place("1", north: 0.001)], on: call, now: now)
    let among = RigMark.marks(of: [place("1", north: 0.001), place("2", north: 0.001), place("3", north: 0.0010001)], on: call, now: now)
    #expect(among.first { $0.id == "1" }?.drawn == alone.first?.drawn && alone.first?.drawn == Point(latitude: 10.001, longitude: 20))
}
