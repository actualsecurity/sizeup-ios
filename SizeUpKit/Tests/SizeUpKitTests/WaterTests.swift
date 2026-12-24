import Foundation
import Testing
@testable import SizeUpAPI
@testable import SizeUpKit

/// The spec's own example answer, with some of its parts replaced.
func surroundings(_ changes: [String: Any] = [:]) throws -> Surroundings {
    let json = try fixture("SizeUp").merging(changes) { $1 }
    return Surroundings(try JSONDecoder().decode(Components.Schemas.SizeUp.self, from: JSONSerialization.data(withJSONObject: json)))
}

private func water(_ changes: [String: Any] = [:]) throws -> Known<Water> { try surroundings(changes).water }

private func hydrant(_ id: String, _ status: String, tested: String? = nil, assumed: String? = nil, feet: Int? = 200) -> [String: Any] {
    ["id": id, "number": id, "status": status, "tested_class": tested as Any? ?? NSNull(), "assumed_class": assumed as Any? ?? NSNull(),
     "flow_gpm": NSNull(), "lay": feet.map { ["length_ft": $0, "path": [[-73.51, 41.52], [-73.5, 41.5]]] as [String: Any] } as Any? ?? NSNull(),
     "straight_ft": 150, "lat": 41.52, "lon": -73.51]
}

private func known(_ near: [[String: Any]], out: [[String: Any]] = []) throws -> Water {
    guard case .known(let water) = try water(["hydrants": ["near": near, "out_of_service": out]]) else { throw HubFailure.unexpected }
    return water
}

@Test func theSpecsExampleHydrantsRead() throws {
    guard case .known(let water) = try water() else { Issue.record("not known"); return }
    let first = try #require(water.usable.first)
    #expect(water.usable.map(\.number) == ["EX-1"] && water.unusable.map(\.number) == ["EX-2"])
    #expect(first.lay?.feet == 210 && first.gallonsPerMinute == 1250 && first.grade == .tested("A"))
    #expect(first.lay?.path.first == first.point)                    // (longitude first on the wire)
}

@Test func aHydrantWithNoWaterIsNeverAmongThoseToUse() throws {
    let dead = [hydrant("1", "oos"), hydrant("2", "dry")]
    let water = try known(dead + [hydrant("3", "unknown"), hydrant("4", "restricted")], out: dead + [hydrant("5", "oos")])
    #expect(water.usable.map(\.id) == ["3", "4"])
    #expect(water.unusable.map(\.id) == ["1", "2", "5"])             // each once
}

@Test func theHubsOrderIsKept() throws {
    let water = try known([hydrant("far", "in_service", feet: 300), hydrant("near", "in_service", feet: 100), hydrant("none", "in_service", feet: nil)])
    #expect(water.usable.map(\.id) == ["far", "near", "none"])
    #expect(water.usable.last?.lay == nil && water.usable.last?.straightFeet == 150)
}

@Test func anAssumedClassIsNotATestedOne() throws {
    let water = try known([hydrant("1", "in_service", tested: "B", assumed: "C"), hydrant("2", "unknown", assumed: "C"), hydrant("3", "flushing")])
    #expect(water.usable.map(\.grade) == [.tested("B"), .assumed("C"), .notKnown])
    #expect(water.usable.last?.status == .other("flushing"))
}

@Test func noneNotKnownAndUnreadAreThreeAnswers() throws {
    #expect(try water(["hydrants": ["near": [], "out_of_service": []]]) == .known(Water(usable: [], unusable: [])))
    #expect(try water(["hydrants": NSNull(), "failed": []]) == .notKnown)
    #expect(try water(["hydrants": NSNull(), "failed": ["hydrants"]]) == .unread)
}

@Test func theRouteDrawnGoesToOneWithNothingAgainstIt() throws {
    let doubtful = [hydrant("1", "restricted", feet: 100), hydrant("2", "frozen", feet: 150)]
    #expect(try known(doubtful + [hydrant("3", "unknown", feet: nil), hydrant("4", "in_service", feet: 300)]).best?.id == "4")
    #expect(try known(doubtful).best?.id == "1")
    #expect(try known([hydrant("5", "oos", feet: 50), hydrant("6", "in_service", feet: nil)]).best == nil)
}
