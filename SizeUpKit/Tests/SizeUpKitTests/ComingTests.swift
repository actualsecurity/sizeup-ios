import Foundation
import Testing
@testable import SizeUpKit

private func body(_ name: String, _ change: (inout [String: Any]) -> Void = { _ in }) throws -> Data {
    var json = try fixture(name)
    change(&json)
    return try JSONSerialization.data(withJSONObject: json)
}

private func change(_ statement: Statement) throws -> Outbox.Change {
    var box = Outbox()
    box.say(statement)
    return try #require(box.next)
}

private func sent(_ hub: FakeHub) async throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: await hub.sent) as? [String: Any])
}

@Test func whoIsComingIsReadWithThoseNotComingLast() async throws {
    let list = try await FakeHub(200, body("ResponseList")).client().coming(to: "1042")
    #expect(list.isOpen && list.answers.map(\.said) == [.toStation, .toStation, .notComing] && list.last == 58)
    #expect(list.count(.toStation) == 2 && list.count(.arrived) == 0)
    #expect(list.mine?.said == .toStation && list.mine?.member.name == "Alex Sample")
}

@Test func havingSaidNothingYetIsReadToo() async throws {
    let list = try await FakeHub(200, body("ResponseList") { $0["mine"] = NSNull(); $0["last_seq"] = NSNull() }).client().coming(to: "1")
    #expect(list.mine == nil && list.last == nil)
}

@Test func aWordTheAppDoesNotKnowDoesNotHideTheOthers() async throws {
    let list = try await FakeHub(200, body("ResponseList") {
        var items = $0["items"] as! [[String: Any]]
        items[0]["status"] = "standing_by"
        $0["items"] = items
    }).client().coming(to: "1")
    #expect(list.answers.map(\.said) == [.toStation, nil, .notComing])
}

@Test func anAnswerIsSentWithItsCountAndAge() async throws {
    let fake = FakeHub(200, try body("ResponseResult"))
    let reply = try await fake.client().send(change(.answer(.toScene, call: "1042")))
    let asked = try #require(await fake.asked), said = try await sent(fake)
    #expect(asked.method == .put && asked.path == "/api/v1/me/incidents/1042/response")
    #expect(said["status"] as? String == "responding" && said["to"] as? String == "scene" && said["seq"] as? Int == 1)
    #expect(try #require(said["age_s"] as? Double) < 5 && said.count == 4)
    guard case .taken(.some) = reply.outcome, case .answer(.some) = reply.standing else { Issue.record("\(reply)"); return }
}

@Test func notComingNamesNoPlace() async throws {
    let fake = FakeHub(200, try body("ResponseResult"))
    _ = try await fake.client().send(change(.answer(.notComing, call: "1")))
    let said = try await sent(fake)
    #expect(said["status"] as? String == "not_coming" && said["to"] == nil)
}

@Test func dutyIsSentWithItsEnd() async throws {
    let fake = FakeHub(200, try body("DutyResult"))
    _ = try await fake.client().send(change(.duty(isOn: true, until: Date(timeIntervalSince1970: 1_767_247_200))))
    let said = try await sent(fake)
    #expect(await fake.asked?.path == "/api/v1/me/duty")
    #expect(said["on"] as? Bool == true && said["until"] as? Double == 1_767_247_200)
}

@Test(arguments: [("superseded", false), ("something_new", false), ("unchanged", true), ("applied", true)])
func onlyWhatTheHubTookCountsAsTaken(result: String, isTaken: Bool) async throws {
    let reply = try await FakeHub(200, body("ResponseResult") { $0["result"] = result }).client().send(change(.answer(.arrived, call: "1")))
    if case .taken = reply.outcome { #expect(isTaken) } else { #expect(!isTaken) }
}

@Test(arguments: [(409, Outbox.Outcome.closed), (404, .refused), (400, .refused), (422, .countUsed)])
func whatTheHubWillNeverTake(status: Int, outcome: Outbox.Outcome) async throws {
    let reply = try await FakeHub(status, Data(#"{"error":{"code":"x","message":"y"}}"#.utf8)).client().send(change(.answer(.toStation, call: "1")))
    #expect(reply.outcome == outcome)
}

@Test(arguments: [429, 500, 503]) func whatMayStillBeTakenIsSentAgain(status: Int) async throws {
    let change = try change(.answer(.toStation, call: "1"))
    await #expect(throws: HubFailure.self) { try await FakeHub(status, Data(#"{"error":{"code":"x","message":"y"}}"#.utf8)).client().send(change) }
}

@Test func dutyThatRanOutIsNotShown() async throws {
    let roster = try await FakeHub(200, body("DutyRoster")).client().roster()
    let end = try #require(roster.onDuty(at: roster.asOf).first?.until)
    // (duty by location has no end, however long after)
    #expect(roster.onDuty(at: end).allSatisfy { $0.until == nil } && !roster.mine.isOn(at: roster.asOf))
}

@Test func dutySaysWhere() async throws {
    func said(_ statement: Statement) async throws -> [String: Any] {
        let fake = FakeHub(200, try body("DutyResult"))
        let reply = try await fake.client().send(change(statement))
        guard case .duty(let duty) = reply.standing else { throw HubFailure.unexpected }
        #expect(duty.place?.name == "Example Engine Co. 1")
        return try await sent(fake)
    }
    #expect(try await said(.duty(isOn: true, until: nil, place: "example-engine-1"))["place"] as? String == "example-engine-1")
    // (a null can't be told from nothing on the way: "" is the hub's word for no firehouse)
    #expect(try await said(.duty(isOn: true, until: nil, place: ""))["place"] as? String == "")
    #expect(try await said(.duty(isOn: true, until: nil))["place"] == nil)
    #expect(try await said(.duty(isOn: false, until: nil, place: "example-engine-1"))["place"] == nil)
}

/// Kept by a version of the app that didn't ask where.
@Test func aDutyKeptWithoutAPlaceIsStillRead() throws {
    let kept = Data(#"{"duty":{"isOn":true}}"#.utf8)
    #expect(try JSONDecoder().decode(Statement.self, from: kept) == .duty(isOn: true, until: nil))
}

@Test func theFirehouseSomeoneIsAtIsSuggested() async throws {
    let roster = try await FakeHub(200, body("DutyRoster")).client().roster(), houses = roster.firehouses
    #expect(houses.map(\.id) == ["example-engine-1", "example-ladder-2"] && roster.onDuty(at: roster.asOf).first?.place?.id == "example-engine-1")
    func here(_ latitude: Double, _ accuracy: Double = 20) -> Here { Here(point: Point(latitude: latitude, longitude: 20.01), accuracy: accuracy) }
    #expect(houses.firehouse(at: here(10.011))?.id == "example-ladder-2")
    #expect(houses.nearest(to: here(10.011)).first?.id == "example-ladder-2")
    #expect(houses.firehouse(at: here(10.02)) == nil)            // a kilometre off: at none of them
    #expect(houses.firehouse(at: here(10.011, 2000)) == nil)     // iOS gave only the neighbourhood
    // The two are 1.5 km apart; seen from between them, neither: and never a guess between two that are close.
    #expect(houses.nearest(to: here(10.011, 2000)) == houses)
    let close = [Firehouse(id: "a", name: "A", point: Point(latitude: 10, longitude: 20)), Firehouse(id: "b", name: "B", point: Point(latitude: 10.0007, longitude: 20))]
    #expect(close.firehouse(at: Here(point: Point(latitude: 10.0001, longitude: 20), accuracy: 120)) == nil)
    #expect(close.firehouse(at: Here(point: Point(latitude: 10.0001, longitude: 20), accuracy: 15))?.id == "a")
    #expect(houses.firehouse(at: nil) == nil && houses.nearest(to: nil) == houses)
    #expect(try await FakeHub(200, body("DutyRoster") { $0["places"] = nil }).client().roster().firehouses.isEmpty)
}

@Test func aDriverIsAskedWhichFirehouseAndRig() async throws {
    let list = try await FakeHub(200, body("ResponseList")).client().coming(to: "1042"), choice = try #require(list.rigChoice)
    #expect(choice.firehouses.map(\.id) == ["example-engine-1", "example-ladder-2"])
    #expect(choice.rigs(at: "example-engine-1").map(\.name) == ["E99"] && choice.rigs(at: "example-engine-1")[0].isDue)
    #expect(choice.rigs(at: nil).isEmpty && choice.others.map(\.name) == ["U99"] && choice.others[0].place == nil)
    #expect(list.answers[0].rig?.name == "E99" && list.answers[0].firehouse?.name == "Example Engine Co. 1")
    #expect(try await FakeHub(200, body("ResponseList") { $0["rig_choice"] = nil }).client().coming(to: "1").rigChoice == nil)
}

@Test func whoElseIsGettingARig() async throws {
    func getting(mine: Bool, _ status: String = "responding", to: Any = "station") async throws -> [String] {
        try await FakeHub(200, body("ResponseList") {
            var items = $0["items"] as! [[String: Any]]
            items[0]["status"] = status
            items[0]["to"] = to
            items.remove(at: 1)                                             // (one holder is enough here)
            $0["items"] = items
            if !mine { $0["mine"] = NSNull() }
        }).client().coming(to: "1").getting("3").map(\.name)
    }
    #expect(try await getting(mine: false) == ["Alex Sample"])
    #expect(try await getting(mine: false, "arrived") == ["Alex Sample"])
    #expect(try await getting(mine: true).isEmpty)
    // "Responding with the rig": to the scene, and the answer has the rig.
    #expect(try await getting(mine: false, to: "scene") == ["Alex Sample"])
}

@Test func theRigIsSentWithToStationAndAloneToTheScene() async throws {
    func said(_ answer: Statement.Answer, _ getting: Statement.Getting?) async throws -> [String: Any] {
        let fake = FakeHub(200, try body("ResponseResult"))
        _ = try await fake.client().send(change(.answer(answer, call: "1", getting: getting)))
        return try await sent(fake)
    }
    let both = try await said(.toStation, .init(place: "example-engine-1", rig: "3"))
    #expect(both["place"] as? String == "example-engine-1" && both["rig"] as? String == "3")
    #expect(try await said(.toStation, .init(place: "example-engine-1"))["rig"] == nil)
    #expect(try await said(.toStation, nil).count == 4)
    // "Responding with the rig" (#1401): the rig and no firehouse.
    let with = try await said(.toScene, .init(place: "example-engine-1", rig: "3"))
    #expect(with["rig"] as? String == "3" && with["place"] == nil)
    #expect(try await said(.toScene, .init(place: "example-engine-1")).count == 4)
    #expect(try await said(.notComing, .init(place: nil, rig: "3"))["rig"] == nil)
}

@Test func whoDrivesTheOtherRigsAndWhoIsCrewAreReadFromTheHub() async throws {
    let list = try await FakeHub(200, body("ResponseList") {
        var choice = $0["rig_choice"] as! [String: Any]
        choice["scene_rigs"] = choice["rigs"]
        choice["scene_others"] = choice["others"]
        $0["rig_choice"] = choice
    }).client().coming(to: "1"), choice = try #require(list.rigChoice)
    #expect(choice.drives == true && choice.rigs.map(\.name) == ["E99", "L99"] && choice.others.map(\.name) == ["U99"])
    #expect(choice.sceneRigs?.map(\.name) == ["E99", "L99"] && choice.sceneOthers.map(\.name) == ["U99"])
    #expect(list.answers.map(\.crew) == [nil, true, nil] && list.mine?.crew == nil)
    #expect(list.answers.filter(list.isCrew).map(\.member.name) == ["Robin Sample"])
}

@Test func aHubFromBeforeDriverListsSaysNoneOfIt() async throws {
    let list = try await FakeHub(200, body("ResponseList") {
        var choice = $0["rig_choice"] as! [String: Any], items = $0["items"] as! [[String: Any]]
        (choice["drives"], choice["others"], items[1]["crew"]) = (nil, nil, nil)
        ($0["rig_choice"], $0["items"]) = (choice, items)
    }).client().coming(to: "1"), choice = try #require(list.rigChoice)
    #expect(choice.drives == nil && choice.others.isEmpty && choice.sceneOthers.isEmpty)
    #expect(list.answers.allSatisfy { $0.crew == nil })
}

/// Kept by a version of the app that didn't ask which rig.
@Test func anAnswerKeptWithoutARigIsStillRead() throws {
    let kept = Data(#"{"answer":{"_0":"toStation","call":"1042"}}"#.utf8)
    #expect(try JSONDecoder().decode(Statement.self, from: kept) == .answer(.toStation, call: "1042"))
}

@Test func lastHeardIsSaidOnlyPastSixHours() {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    #expect(hoursUnheard(since: nil, at: now) == nil)
    #expect(hoursUnheard(since: now.addingTimeInterval(-6 * 3600), at: now) == nil)
    #expect(hoursUnheard(since: now.addingTimeInterval(-7.5 * 3600), at: now) == 7)
    #expect(hoursUnheard(since: now.addingTimeInterval(60), at: now) == nil)
}

@Test @MainActor func theRostersPeopleSayWhenTheirPhonesWereHeard() async throws {
    let roster = try await FakeHub(200, body("DutyRoster")).client().roster()
    let entries = roster.onDuty(at: roster.asOf)
    #expect(entries.contains { $0.until == nil && $0.heard != nil })
    #expect(entries.contains { $0.heard == nil })
}

@Test func dutyByLocationLastsUntilTheyLeave() async throws {
    let now = Date(timeIntervalSince1970: 1_767_200_000)
    func ends(_ until: TimeInterval?, auto: Bool = true, on: Bool = true) async throws -> Bool {
        let mine: [String: Any] = ["on": on, "auto": auto, "since": now.timeIntervalSince1970, "updated_at": now.timeIntervalSince1970,
                                   "until": until.map { now.timeIntervalSince1970 + $0 } ?? NSNull(), "place": NSNull()]
        return try await FakeHub(200, body("DutyRoster") { $0["mine"] = mine }).client().roster().mine.endsOnLeaving(at: now)
    }
    #expect(try await ends(nil))
    // (an older hub: 12 hours after the phone's last word)
    #expect(try await ends(11.5 * 3600))
    // Left: the hub says when, 4 hours on at most.
    #expect(try await !ends(120))
    #expect(try await !ends(4 * 3600))
    #expect(try await !ends(12 * 3600, auto: false))
    #expect(try await !ends(nil, on: false))
}

/// Answers as the hub lists them: (id, name, status, to, rig, when).
private func list(_ answers: [(String, String, String, String?, Bool, Double)]) async throws -> Coming {
    try await FakeHub(200, body("ResponseList") {
        let one = ($0["items"] as! [[String: Any]])[0]
        $0["items"] = answers.map { id, name, status, to, hasRig, at -> [String: Any] in
            var item = one
            item["person"] = ["id": id, "name": name, "callsign": ""]
            item["status"] = status
            item["to"] = to as Any? ?? NSNull()
            item["rig"] = hasRig ? ["id": "3", "name": "E99"] : nil
            item["updated_at"] = at
            return item
        }
        $0["mine"] = NSNull()
        $0["rig_choice"] = nil                                              // (a hub that says nothing of who drives)
    }).client().coming(to: "1")
}

@Test func whoPickedARigFirstComesFirstAndTheOthersAreCrew() async throws {
    let coming = try await list([("1", "Alex Sample", "responding", "station", true, 300),
                                 ("2", "Casey Example", "responding", "scene", true, 100),
                                 ("3", "Drew Sample", "responding", "scene", false, 50),
                                 ("4", "Emery Example", "not_coming", nil, true, 40),
                                 ("5", "Finley Sample", "responding", "station", false, 30)])
    #expect(coming.getting("3").map(\.name) == ["Casey Example", "Alex Sample"])
    #expect(coming.answers.filter(coming.isCrew).map(\.member.name) == ["Alex Sample"])
}

@Test func whoHasArrivedIsNotMadeCrewByTheTimeOfArriving() async throws {
    // (the time of an answer is its last tap: arriving moves it past a later pick)
    let coming = try await list([("1", "Alex Sample", "arrived", "station", true, 900),
                                 ("2", "Casey Example", "responding", "station", true, 200)])
    #expect(coming.getting("3").map(\.name) == ["Alex Sample", "Casey Example"])
    #expect(coming.answers.filter(coming.isCrew).map(\.member.name) == ["Casey Example"])
}

@Test func thePickedRigIsSaidWithWhoElseHasIt() async throws {
    let two = try await list([("1", "Casey Example", "responding", "station", true, 100),
                              ("2", "Alex Sample", "responding", "station", true, 200)]).getting("3")
    #expect(RigPage.with("E99", []) == "E99")
    #expect(RigPage.with("E99", [two[0]]) == "E99 with Casey")
    #expect(RigPage.with("E99", two) == "E99 with Casey +1")
    #expect(RigPage.with("E99", two, inFull: true) == "E99 with Casey Example and Alex Sample")
    #expect(RigPage.offered("E99", []) == "E99")
    #expect(RigPage.offered("E99", [two[0]]) == "E99 · Casey has it")
    #expect(RigPage.offered("E99", two) == "E99 · Casey and Alex have it")
}
