import Foundation
import OpenAPIRuntime
import SizeUpAPI
import Testing
@testable import SizeUpKit

private func answering(_ name: String, _ status: Int = 200, retryAfter: String? = nil) throws -> FakeHub {
    FakeHub(status, try JSONSerialization.data(withJSONObject: fixture(name)), retryAfter: retryAfter)
}

@Test func placesAreSearchedWithWhatWasTyped() async throws {
    let fake = try answering("PlaceList")
    let found = try await fake.client().places("100 Exam")
    #expect(found.places.map(\.label) == ["100 Example Ave", "Example School"] && !found.needsNumber)
    #expect(found.places[1].whereabouts == "200 Example Ave, Exampleton")
    #expect(await fake.asked?.path == "/api/v1/places?q=100%20Exam")
}

@Test func aPlacesSizeUpIsNoCallAndCarriesWhatACallThereWould() async throws {
    let fake = try answering("PlaceSizeUp")
    guard case .found(let there) = try await fake.client().placeSizeUp("eyJ2IjoxfQ") else { Issue.record("not found"); return }
    #expect(!there.call.isOpen && there.call.units.isEmpty && there.call.number == nil)
    #expect(there.call.critical.map(\.text) == ["Invented hazard for the example."])
    #expect(there.call.facts[.access]?.map(\.title) == ["Knox box"])
    #expect(there.isWhole && there.place.point == Point(latitude: 41.5, longitude: -73.5))
}

@Test func notesThatCouldNotBeReadAreNotNone() async throws {
    var body = try fixture("PlaceSizeUp")
    (body["premise"], body["failed"]) = (NSNull(), ["premise"])
    let fake = FakeHub(200, try JSONSerialization.data(withJSONObject: body))
    guard case .found(let there) = try await fake.client().placeSizeUp("x") else { Issue.record("not found"); return }
    #expect(there.isNotesUnread && !there.isWhole)
}

@Test func aPlacesSiteDocumentsAreReadAndCounted() async throws {
    var body = try fixture("PlaceSizeUp")
    body["documents"] = try fixture("SizeUpDocuments")["documents"]
    let fake = FakeHub(200, try JSONSerialization.data(withJSONObject: body))
    guard case .found(let there) = try await fake.client().placeSizeUp("x") else { Issue.record("not found"); return }
    guard case .known(let documents) = there.around.documents else { Issue.record("no documents"); return }
    #expect(documents.map(\.title) == ["Example first floor", "Example rear door"])
    #expect(there.noteCount == 1 && there.documentCount == 2 && there.isWhole)
    // (a call's tab counts by the same rule)
    let (counted, bare) = (there.call.buildingCounts(there.around), there.call.buildingCounts(nil))
    #expect(counted.notes == 1 && counted.documents == 2 && bare.documents == 0)
}

@Test func aPlacesDocumentsThatCouldNotBeReadDontHideItsNotes() async throws {
    var body = try fixture("PlaceSizeUp")
    (body["documents"], body["failed"]) = (NSNull(), ["documents"])
    let fake = FakeHub(200, try JSONSerialization.data(withJSONObject: body))
    guard case .found(let there) = try await fake.client().placeSizeUp("x") else { Issue.record("not found"); return }
    #expect(there.around.documents == .unread && !there.isWhole)
    #expect(!there.isNotesUnread && there.noteCount == 1 && there.documentCount == 0)
}

private func place(_ change: (inout [String: Any]) throws -> Void) async throws -> PlaceSizeUp {
    var body = try fixture("PlaceSizeUp")
    try change(&body)
    let fake = FakeHub(200, try JSONSerialization.data(withJSONObject: body))
    guard case .found(let there) = try await fake.client().placeSizeUp("x") else { throw HubFailure.unexpected }
    return there
}

@Test func theDepartmentsOwnBuildingAndTheNoticesThereAreRead() async throws {
    let there = try await place { body in
        var building = try #require(body["building"] as? [String: Any])
        (building["at_point"], building["name"], building["floors"], building["notes"]) = (false, "Example Hall", 3, "Invented note.\nSecond line.")
        body["building"] = building
        body["place_notices"] = [["incident_id": "990", "title": "Hydrant out of service", "until_at": NSNull(), "open_ended": true]]
    }
    guard case .known(let building) = there.around.building else { Issue.record("no building"); return }
    #expect(building.name == "Example Hall" && building.floors == 3 && building.notes == "Invented note.\nSecond line.")
    #expect(!building.mayBeAnother)
    #expect(there.call.placeNotices.map(\.id) == ["990"])

    // (couldn't be read this time: what was there stays, and it is asked again)
    let unread = try await place { $0["failed"] = ["notices"] }
    #expect(!unread.isWhole && unread.keeping(there).call.placeNotices.map(\.id) == ["990"])
}

@Test func whatTheDepartmentHasNotRecordedIsNotThere() async throws {
    let there = try await place { _ in }
    guard case .known(let building) = there.around.building else { Issue.record("no building"); return }
    #expect(building.name.isEmpty && building.floors == nil && building.notes.isEmpty)
    #expect(there.call.placeNotices.isEmpty && !there.isNoticesUnread)
}

@Test func aHazardMarkedOnTheMapIsListedWithTheHazardsAndKeepsItsPin() async throws {
    let there = try await place { body in
        var points = try #require(body["preplan"] as? [[String: Any]])
        (points[0]["kind"], points[0]["priority"]) = ("hazard", 2)
        body["preplan"] = points
    }
    let hazards = there.call.facts[.hazards, default: []]
    #expect(hazards.map(\.kind) == ["hazard", "hazard"] && hazards.last?.point != nil)
    #expect(there.call.facts[.other] == nil)
}

@Test func whatIsFiledUnderAnotherAddressComesAfterAndIsNeverCritical() async throws {
    let there = try await place { body in
        var notes = try #require(body["premise"] as? [[String: Any]])
        var other = notes[0]
        (other["id"], other["at_address"]) = ("8", "109 Example St")
        notes.insert(other, at: 0)
        body["premise"] = notes
        var documents = try #require(try fixture("SizeUpDocuments")["documents"] as? [[String: Any]])
        documents[0]["at_address"] = "109 Example St"
        body["documents"] = documents
    }
    #expect(there.call.facts[.hazards]?.map(\.id) == ["note-7", "note-8"])
    #expect(there.call.facts[.hazards]?.map(\.atAddress) == [nil, "109 Example St"])
    #expect(there.call.critical.map(\.id) == ["note-7"] && there.noteCount == 2)
    guard case .known(let documents) = there.around.documents else { Issue.record("no documents"); return }
    #expect(documents.map(\.id) == ["15", "12"] && documents.last?.atAddress == "109 Example St")
}

@Test func theLookUpLimitSaysUntilWhenAndAShortWaitIsJustBusy() async throws {
    let now = Date(timeIntervalSince1970: 1_767_225_600)
    let limit = FakeHub(429, Data(#"{"error": {"code": "rate_limited", "message": "x"}}"#.utf8), retryAfter: "540")
    guard case .limit(let until) = try await limit.client().placeSizeUp("x", now: now) else { Issue.record("no limit"); return }
    #expect(until == now.addingTimeInterval(540))
    let briefly = FakeHub(429, Data(#"{"error": {"code": "rate_limited", "message": "x"}}"#.utf8), retryAfter: "1")
    await #expect(throws: HubFailure.busy) { try await briefly.client().placeSizeUp("x", now: now) }
}

@Test func aPlaceThatCanNoLongerBeReadIsGone() async throws {
    let fake = FakeHub(404, Data(#"{"error": {"code": "not_found", "message": "x"}}"#.utf8))
    guard case .gone = try await fake.client().placeSizeUp("x") else { Issue.record("not gone"); return }
}

private actor Asked {
    private(set) var texts: [String] = []
    func note(_ text: String) { texts.append(text) }
}

@Test @MainActor func typingAsksOnceItPausesAndOnlyFromThreeCharacters() async {
    let asked = Asked()
    let finder = PlaceFinder(pause: .milliseconds(20)) { text in
        await asked.note(text)
        return FoundPlaces(places: [], needsNumber: true)
    }
    finder.text = "10"
    await finder.look()
    #expect(finder.answer == .waiting)
    // (a key struck before the pause is over: the look for the text before is cancelled, as the screen does it)
    finder.text = "100"
    let first = Task { await finder.look() }
    await Task.yield()
    first.cancel()
    finder.text = "  100   Exam "
    await finder.look()
    #expect(await asked.texts == ["100 Exam"])
    #expect(finder.answer == .found(FoundPlaces(places: [], needsNumber: true)))
}

@Test @MainActor func theAnswerToTextThatHasChangedIsDropped() async {
    let finder = PlaceFinder(pause: .zero) { text in
        try? await Task.sleep(for: .milliseconds(text == "old text" ? 150 : 0))
        return FoundPlaces(places: [], needsNumber: text == "old text")
    }
    finder.text = "old text"
    let slow = Task { await finder.look() }
    try? await Task.sleep(for: .milliseconds(30))
    finder.text = "new text"
    await finder.look()
    await slow.value
    #expect(finder.answer == .found(FoundPlaces(places: [], needsNumber: false)))
}

@Test func aMaydayOrANewCallInterruptsWhatIsBeingReadAndANoticeDoesNot() throws {
    func call(_ id: String, notice: Bool = false) throws -> SizeUp {
        var body = try fixture("Incident")
        (body["id"], body["notice"]) = (id, notice)
        body["emergency"] = false
        let data = try JSONSerialization.data(withJSONObject: body)
        return SizeUp(try JSONDecoder().decode(Components.Schemas.Incident.self, from: data), asOf: 0)
    }
    let first = try call("1"), second = try call("2"), notice = try call("3", notice: true)
    let before = Pressing(urgent: [], calls: [first])
    #expect(!Pressing(urgent: [], calls: [first, notice]).interrupts(before))
    #expect(!Pressing(urgent: [], calls: []).interrupts(before))
    #expect(Pressing(urgent: [], calls: [first, second]).interrupts(before))
    #expect([first, second, notice].calls(since: ["1"]).map(\.id) == ["2"])
}

@Test @MainActor func aBusySearchIsAskedAgainLessAndLessOften() {
    #expect(PlaceFinder.wait(after: .seconds(2)) == .seconds(4))
    #expect(PlaceFinder.wait(after: .seconds(16)) == .seconds(30))
}
