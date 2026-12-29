import Foundation
import Testing
@testable import SizeUpKit

/// The hub's list at its time 1000, with one warning.
private func list(_ status: String = "open", phone: Bool = true, button: String? = "Casey Example", canceledAt: Double? = nil,
                  call: String? = nil, canSend: Bool = false, details: [String: Any]? = nil) async throws -> IncomingList {
    var sources: [[String: Any]] = []
    if phone { sources.append(["kind": "phone", "at": 990, "by": NSNull(), "cancelled_at": NSNull()]) }
    if let button {
        sources.append(["kind": "button", "at": 995, "by": ["id": "12", "name": button, "callsign": ""], "cancelled_at": canceledAt ?? NSNull() as Any])
    }
    var page = try #require(try fixture("IncomingPageResult")["page"] as? [String: Any])
    page.merge(["id": "7", "status": status, "my_key": NSNull(), "sources": sources, "at": 990, "expires_at": 1290,
                "incident_id": call ?? NSNull() as Any, "details": details ?? ["type": NSNull(), "type_name": NSNull(), "note": ""]]) { $1 }
    let json: [String: Any] = ["items": [page], "can_raise": canSend, "cooldown_until": NSNull(), "server_time": 1000, "rev": "0a1b2c3d4e5f6a7b"]
    return try await FakeHub(200, JSONSerialization.data(withJSONObject: json)).client().incoming()
}

private func rows(_ list: IncomingList, after: Int = 0, calls: Set<SizeUp.ID> = []) -> [PossibleCall] {
    PossibleCall.all(in: list, at: list.heard + .seconds(after), calls: calls)
}

@Test func everyoneSeesAnOpenOneWhetherRungPagedOrBoth() async throws {
    for (phone, button) in [(true, nil as String?), (false, "Casey Example"), (true, "Casey Example")] {
        let row = try #require(rows(try await list(phone: phone, button: button)).first)
        #expect(row.phoneRang == phone && row.sender == button && !row.isCanceled && row.unread == nil)
    }
}

@Test func whatTheSenderSaysItMayBeShowsUntilItIsCanceled() async throws {
    let details: [String: Any] = ["type": "structure", "type_name": "Structure fire", "note": "Smoke seen from the road"]
    let row = try #require(rows(try await list(details: details)).first)
    #expect(row.typeName == "Structure fire" && row.note == "Smoke seen from the road")
    let canceled = try #require(rows(try await list("cancelled", phone: false, canceledAt: 998, details: details)).first)
    #expect(canceled.typeName == nil && canceled.note.isEmpty)
}

@Test func theTitleSaysACallIsComingWhileAPressStands() async throws {
    let typed: [String: Any] = ["type": "structure", "type_name": "Structure fire", "note": ""]
    for phone in [true, false] {
        #expect(rows(try await list(phone: phone, details: typed)).first?.title == "Incoming call: Structure fire")
        #expect(rows(try await list(phone: phone)).first?.title == "Incoming call")
    }
    // (a sender with no name is a press all the same)
    #expect(rows(try await list(button: "")).first?.title == "Incoming call")
    // The station phone alone, and a press withdrawn while it rings.
    #expect(rows(try await list(button: nil)).first?.title == "Possible call")
    #expect(rows(try await list(canceledAt: 998, details: typed)).first?.title == "Possible call")
    // A page with no ring, canceled.
    #expect(rows(try await list("cancelled", phone: false, canceledAt: 998, details: typed)).first?.title == "Possible call canceled")
}

@Test func itGoesWhenTheHubSaysItIsOver() async throws {
    for status in ["matched", "dismissed", "expired", "something-new"] {
        #expect(rows(try await list(status, call: status == "matched" ? "1042" : nil)).isEmpty)
    }
    // (tied to a call that is on the list, though the status hasn't caught up)
    #expect(rows(try await list(call: "1042"), calls: ["1042"]).isEmpty)
}

@Test func aCanceledOneSaysSoBriefly() async throws {
    let canceled = try await list("cancelled", phone: false, canceledAt: 998)
    #expect(rows(canceled).first?.isCanceled == true && rows(canceled).first?.sender == "Casey Example")
    #expect(rows(canceled, after: 57).count == 1)
    #expect(rows(canceled, after: 59).isEmpty)
}

@Test func unheardItSaysHowOldAndDoesNotStand() async throws {
    let open = try await list()
    #expect(rows(open, after: 29).first?.unread == nil)
    #expect(rows(open, after: 47).first?.unread == 40)
    // (by the hub's clock it ends at 1290, whatever the phone's says)
    #expect(rows(open, after: 289).count == 1)
    #expect(rows(open, after: 290).isEmpty)
}

@Test @MainActor func aViewerReadsOftenOnlyWhileOneIsOpen() async throws {
    for (status, pause) in [("open", 5), ("dismissed", 60)] {
        let answer = try await list(status)
        let button = IncomingButton(hub: Listing(answer: answer), store: nil, patience: 1, tooOld: 2, retry: 1)
        await button.read()
        #expect(button.pause == .seconds(pause) && !button.canSend)
    }
}

@Test @MainActor func newsIsSpreadForEveryoneButTheSender() async throws {
    for (key, isSender) in [(nil as String?, false), ("0f8fad5b-d9cb-469f-a165-70867728950e", true)] {
        var page = try #require(try fixture("IncomingPageResult")["page"] as? [String: Any])
        page.merge(["status": "open", "my_key": key ?? NSNull() as Any,
                    "sources": [["kind": "button", "at": 995, "by": ["id": "12", "name": "Casey Example", "callsign": ""], "cancelled_at": NSNull()]]]) { $1 }
        let json: [String: Any] = ["items": [page], "can_raise": true, "cooldown_until": NSNull(), "server_time": 1000, "rev": "0a1b2c3d4e5f6a7b"]
        let answer = try await FakeHub(200, JSONSerialization.data(withJSONObject: json)).client().incoming()
        let button = IncomingButton(hub: Listing(answer: answer), store: nil, patience: 1, tooOld: 2, retry: 1)
        await button.read()
        for _ in 0..<50 {
            let wait = button.spread
            #expect(isSender ? wait == .zero : (.zero ... .milliseconds(500)).contains(wait))
        }
    }
}

private struct Listing: IncomingHub {
    let answer: IncomingList
    func incoming() async throws(HubFailure) -> IncomingList { answer }
    func press(key: String, age: TimeInterval, isAnotherCall: Bool, details: CallDetails?) async throws(HubFailure) -> PressAnswer { throw .unexpected }
    func describePress(key: String, details: CallDetails) async throws(HubFailure) -> DetailsAnswer { throw .unexpected }
    func cancelPress(key: String) async throws(HubFailure) -> CancelAnswer { throw .unexpected }
}
