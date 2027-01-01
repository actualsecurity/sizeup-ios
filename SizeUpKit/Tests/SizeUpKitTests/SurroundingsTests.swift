import SizeUpAPI
import Foundation
import Testing
@testable import SizeUpKit

private func part(_ name: String, _ changes: [String: Any]) throws -> Surroundings {
    let example = try #require(try fixture("SizeUp")[name] as? [String: Any])
    return try surroundings([name: example.merging(changes) { $1 }])
}

@Test func theSpecsExampleBuildingReads() throws {
    guard case .known(let building) = try surroundings().building else { Issue.record("not known"); return }
    #expect(building.isAtCall && building.heightFeet == 32 && building.heightAsOf == "2023-04-02")
    #expect(building.use == "Two family" && building.yearBuilt == 1927 && building.lotLivingSquareFeet == 2140)
    #expect(building.hasRecord && building.recordAsOf == "2025 roll, May 2026")
}

@Test func aPropertyClassWithNoNameIsShownAsItsNumber() throws {
    guard case .known(let building) = try part("building", ["use_code": "999"]).building else { Issue.record("not known"); return }
    #expect(building.use == "Property class 999")
}

@Test func aBuildingWithOnlyAHeightHasNoRecord() throws {
    let blank: [String: Any] = ["year_built": NSNull(), "living_area_sqft": NSNull(), "style": "", "use_code": "", "heat": "", "fuel": "", "record_as_of": "", "at_point": false]
    guard case .known(let building) = try part("building", blank).building else { Issue.record("not known"); return }
    #expect(!building.hasRecord && !building.isAtCall && building.use == nil && building.heightFeet == 32)
}

@Test func theSpecsExampleHistoryReads() throws {
    guard case .known(let history) = try surroundings().history else { Issue.record("not known"); return }
    let last = try #require(history.recent.first)
    #expect(history.total == 2 && history.pastYear == 1 && history.pastYearFalseAlarms == 1)
    #expect(history.pastYearByKind == [.init(kind: "Alarm", calls: 1)])
    #expect(last.kind == "Alarm" && last.detail == "Commercial" && last.outcome == "False" && !last.isOpen && last.units == ["E61"])
}

@Test func anOpenEarlierCallHasNoOutcome() throws {
    let recent: [String: Any] = ["incident_id": "5", "number": NSNull(), "created_at": 1.0, "type": "NEW", "subtype": "", "disposition": "", "status": "open", "units": []]
    guard case .known(let history) = try part("history", ["recent": [recent]]).history else { Issue.record("not known"); return }
    #expect(history.recent.first?.isOpen == true && history.recent.first?.outcome == "" && history.recent.first?.kind == "NEW")
}

@Test func aPartThatCouldNotBeReadKeepsTheLastGoodOne() throws {
    let good = try surroundings()
    let bad = try surroundings(["building": NSNull(), "history": NSNull(), "failed": ["building"]])
    #expect(bad.building == .unread && bad.history == .notKnown && !bad.isWhole && good.isWhole)
    #expect(bad.keeping(good).building == good.building)
    #expect(good.waterAsOf != nil && Surroundings.unread.waterAsOf == nil)
    #expect(bad.keeping(good).history == .notKnown)                  // (answered: it isn't known any more)
    #expect(Surroundings.unread.keeping(good) == good && Surroundings.unread.keeping(nil) == .unread)
}

/// The call map lights a building only by the hub's word, so the word must reach it: none is a guess.
@Test func theCallsBuildingsAreTheHubsOwnAndAreKeptThroughAFailedRead() throws {
    func read(_ ids: Any) throws -> Surroundings {
        var answer = try fixture("SizeUp")
        answer["outline_ids"] = ids
        let data = try JSONSerialization.data(withJSONObject: answer)
        return Surroundings(try JSONDecoder().decode(Components.Schemas.SizeUp.self, from: data))
    }
    let known = try read(["buildings/1", "buildings/2"])
    #expect(known.buildings == ["buildings/1", "buildings/2"])
    #expect(try read(NSNull()).keeping(known).buildings == known.buildings)
    #expect(try read([String]()).keeping(known).buildings == [])
}
