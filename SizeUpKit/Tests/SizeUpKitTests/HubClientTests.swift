import Foundation
import HTTPTypes
import OpenAPIRuntime
import Testing
@testable import SizeUpKit

let hub = URL(string: "https://hub.example.org")!

/// Answers every request the same way, and keeps the last one.
actor FakeHub: ClientTransport {
    let status: Int, body: Data, error: (any Error)?, type: String
    private let retryAfter: String?
    private(set) var asked: HTTPRequest?
    private(set) var sent = Data()

    init(_ status: Int = 200, _ body: Data = Data(), error: (any Error)? = nil, type: String = "application/json", retryAfter: String? = nil) {
        (self.status, self.body, self.error, self.type, self.retryAfter) = (status, body, error, type, retryAfter)
    }

    func send(_ request: HTTPRequest, body said: HTTPBody?, baseURL _: URL, operationID _: String) async throws -> (HTTPResponse, HTTPBody?) {
        asked = request
        if let said { sent = try await Data(collecting: said, upTo: 65536) }
        if let error { throw error }
        var headers: HTTPFields = [.contentType: type]
        headers[.retryAfter] = retryAfter
        return (HTTPResponse(status: .init(code: status), headerFields: headers), HTTPBody(body))
    }

    nonisolated func client(_ credential: any Credential = FixedToken("a-token")) -> HubClient {
        HubClient(hub: hub, credential: credential, transport: self)
    }
}

@Test func aCallIsReadWithTheDevicesToken() async throws {
    let fake = FakeHub(200, try JSONSerialization.data(withJSONObject: fixture("IncidentDetail")))
    let call = try await fake.client().sizeUp("1042")
    #expect(call.id == "1042")
    let asked = try #require(await fake.asked)
    #expect(asked.method == .get && asked.path == "/api/v1/incidents/1042")
    #expect(asked.headerFields[.authorization] == "Bearer a-token")
}

private struct NoToken: Credential {
    let why: HubFailure
    func token(insteadOf _: RefusedToken?) throws(HubFailure) -> String { throw why }
}

@Test(arguments: [HubFailure.signInNeeded, .unreachable, .phoneLocked]) func withNoTokenNothingIsAskedAndItSaysWhy(why: HubFailure) async {
    let fake = FakeHub()
    await #expect(throws: why) { try await fake.client(NoToken(why: why)).board() }
    #expect(await fake.asked == nil)
}

@Test(arguments: [(401, HubFailure.signInNeeded), (403, .notAllowed), (404, .noSuchCall), (429, .busy), (503, .busy),
                  (500, .unexpected)])
func everyRefusalSaysWhatToDo(status: Int, failure: HubFailure) async {
    let fake = FakeHub(status, Data(#"{"error":{"code":"x","message":"y"}}"#.utf8))
    await #expect(throws: failure) { try await fake.client().sizeUp("1") }
}

@Test(arguments: [(#"{"error":{"code":"user_inactive","message":"y"}}"#, HubFailure.accountInactive), ("<html>Blocked</html>", .unexpected)])
func onlyTheHubTurnsAnAccountOff(body: String, failure: HubFailure) async {
    await #expect(throws: failure) { try await FakeHub(403, Data(body.utf8)).client().board() }
}

@Test func noNetworkIsNotABadAnswer() async {
    await #expect(throws: HubFailure.unreachable) { try await FakeHub(error: URLError(.notConnectedToInternet)).client().board() }
    await #expect(throws: HubFailure.unexpected) { try await FakeHub(200, Data("[]".utf8)).client().board() }
}

/// Against a real hub on this Mac: sizeup's tools/mobile_hub.py, filled by tools/dev_seed.py --building.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SIZEUP_HUB"] != nil))
func aLocalHubsStructureFire() async throws {
    let url = try #require(ProcessInfo.processInfo.environment["SIZEUP_HUB"].flatMap(URL.init(string:)))
    let client = HubClient(hub: url, credential: FixedToken("dev-local"))
    let fire = try #require(try await client.board().calls.first { $0.kind == "Structure fire" })
    let call = try await client.sizeUp(fire.id)
    #expect(call.units.map(\.name).sorted() == ["E60", "E63", "L31"])
    #expect(call.critical.contains { $0.text.contains("truss roof") })
    #expect(call.facts[.shutoffs]?.count == 2 && call.facts[.occupants]?.count == 1)
}
