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
