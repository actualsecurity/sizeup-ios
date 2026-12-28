import Foundation
import Testing
@testable import SizeUpKit

@Test func closedCallsAreListedTheLastClosedFirstWithoutTheDismissed() async throws {
    let one = try fixture("Incident")
    func call(_ id: String, _ status: String, _ closed: Double) -> [String: Any] {
        one.merging(["id": id, "status": status, "created_at": 1000.0, "closed_at": closed, "disposition": "X1", "disposition_name": "Good intent"]) { $1 }
    }
    let fake = FakeHub(200, try JSONSerialization.data(withJSONObject: [
        "items": [call("1", "closed", 1200), call("2", "dismissed", 1300), call("3", "closed", 1400)],
        "next": NSNull(), "server_time": 2000.0, "rev": "5d4c3b2a19080706"]))
    let list = try await fake.client().closedCalls()
    #expect(list.map(\.id) == ["3", "1"] && list.allSatisfy { !$0.call.isOpen })
    #expect(list.first?.closed == Date(timeIntervalSince1970: 1400) && list.first?.outcome == "Good intent")
    #expect(await fake.asked?.path?.contains("state=recent") == true)
}
