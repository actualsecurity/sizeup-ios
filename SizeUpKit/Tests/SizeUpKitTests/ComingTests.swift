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
    #expect(list.isOpen && list.answers.map(\.said) == [.toStation, .notComing] && list.last == 58)
    #expect(list.count(.toStation) == 1 && list.count(.arrived) == 0)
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
    #expect(list.answers.map(\.said) == [nil, .notComing])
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

@Test(arguments: [(409, Outbox.Outcome.refused), (404, .refused), (400, .refused), (422, .countUsed)])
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
    #expect(roster.onDuty(at: end).isEmpty && !roster.mine.isOn(at: roster.asOf))
}
