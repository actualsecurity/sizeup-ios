import Foundation
import Testing
@testable import SizeUpKit

private func body(_ name: String, _ change: (inout [String: Any]) -> Void = { _ in }) throws -> Data {
    var json = try fixture(name)
    change(&json)
    return try JSONSerialization.data(withJSONObject: json)
}

/// The meta of a hub with the features named.
private func meta(_ features: [String: Bool]) -> Data {
    try! JSONSerialization.data(withJSONObject: ["api": "1.0", "min_app": ["ios": "0.0.0", "android": "0.0.0"], "features": features, "server_time": 0, "epoch": NSNull()])
}

@Test func withoutProfilesOnTheHubNothingMoreIsAsked() async throws {
    let fake = FakeHub(200, meta(["profiles": false]))
    #expect(try await fake.client().profile() == nil)
    #expect(await fake.asked?.path == "/api/v1/meta")
}

@Test func titlesAreShownRankFirstAndCounted() async throws {
    let list = try await FakeHub(200, body("ResponseList")).client().coming(to: "1042")
    #expect(list.answers.flatMap(\.member.titles).map(\.short) == ["ECC"])
    #expect(list.qualCounts.map(\.short) == ["ECC", "LCC"])
    #expect(list.qualCounts.map(\.coming) == [1, 0])
    #expect(list.qualCounts.first?.toStation == 1)
    let roster = try await FakeHub(200, body("DutyRoster")).client().roster()
    #expect(roster.onDuty(at: .distantPast).first?.member.titles.map(\.short) == ["LT"])
}

@Test func aHubWithoutProfilesSendsNeither() async throws {
    let list = try await FakeHub(200, body("ResponseList") { $0["qual_counts"] = nil }).client().coming(to: "1042")
    #expect(list.qualCounts.isEmpty)
}

/// "None" is said as null, which the hub asks for: a body with no company at all is refused.
@Test(arguments: [String?.none, "example-ladder-co"]) func theCompanyIsSaidEvenWhenItIsNone(company: String?) async throws {
    let fake = FakeHub(200, try body("MyProfile"))
    _ = try await fake.client().setCompany(company)
    let sent = try #require(try JSONSerialization.jsonObject(with: await fake.sent) as? [String: Any])
    #expect(Array(sent.keys) == ["company"])
    #expect(sent["company"] as? String == company)
}

@Test func theOwnCompanysFirehouseIsToldFromTheProfile() async throws {
    let profile = try await FakeHub(200, try body("MyProfile")).client().setCompany("example-engine-co")
    #expect(profile.homeFirehouse == "example-engine-1")
}

@Test(arguments: [("72000", TimeInterval?.some(72000)), (nil, nil)]) func theDailyLimitIsNotBusy(header: String?, wait: TimeInterval?) async {
    let said = Data(#"{"error":{"code":"rate_limited","message":"try again later"}}"#.utf8)
    let fake = FakeHub(429, said, retryAfter: header)
    await #expect(throws: CompanyFailure.tooOften(wait)) { try await fake.client().setCompany(nil) }
    let busy = FakeHub(503, said, retryAfter: "5")
    await #expect(throws: CompanyFailure.hub(.busy)) { try await busy.client().setCompany(nil) }
}

@Test func theWaitIsSaidAsTheHubGivesIt() {
    let said = [nil, 86000, 7200, 600, 30].map { CompanyFailure.tryAgain(after: $0) }
    #expect(said == ["Try again tomorrow", "Try again tomorrow", "Try again in 2 hours", "Try again in 10 minutes", "Try again in a minute"])
}

@MainActor @Test func aFailedChangeIsKeptUntilSigningOut() async throws {
    let own = OwnProfile(hub: FakeHub(503, Data(#"{"error":{"code":"busy","message":"busy"}}"#.utf8)).client())
    await own.pick("example-ladder-co")
    #expect(own.failure == .hub(.busy) && !own.isSaving)
    // (opening the screen again reads; a read that fails says nothing new)
    await own.read()
    #expect(own.failure == .hub(.busy))
    own.forget()
    #expect(own.failure == nil)
}

@MainActor @Test func aSaveThatWorksClearsTheFailure() async throws {
    let own = OwnProfile(hub: FakeHub(200, try body("MyProfile")).client())
    await own.pick("example-ladder-co")
    #expect(own.failure == nil && own.profile != nil && !own.isSaving)
}
