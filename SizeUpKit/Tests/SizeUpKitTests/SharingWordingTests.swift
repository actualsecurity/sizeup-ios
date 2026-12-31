import Foundation
import HTTPTypes
import OpenAPIRuntime
import Testing

@testable import SizeUpKit

private let start = Date(timeIntervalSince1970: 1_700_000_000)

private func share(_ consent: RigConsent?, has: Int?, asks: Int = 2) -> RigShare {
    var share = RigShare()
    share.heard(consent: consent, wording: has.map { SharingWording(asks: asks, has: $0) })
    return share
}

private func ask(_ share: RigShare, answered: Bool = false, saidNo: Bool = false, quiet: Bool = true, keptOld: Bool = false,
                 always: Bool = true) -> RigAsk? {
    RigAsk(share: share, isAnswered: answered, isAlways: always, isAllowOffered: true, isAlwaysOffered: always, isOffClosed: true,
           isAlertsAsked: true, isQuiet: quiet, isSaidNo: saidNo, isKeptOld: keptOld)
}

@Test func theNewWordsAreAskedOfAYesToTheOldOnesAndOfSomebodyWithNoAnswer() {
    #expect(ask(share(.on, has: 1), answered: true) == .changed)     // (a yes from before: told what is new, once)
    #expect(ask(share(.unasked, has: 0)) == .share)
    #expect(ask(share(nil, has: 0)) == .share)                        // (never asked before this wording)
    #expect(ask(share(.unasked, has: 0), answered: true) == .share)   // (the hub has no answer, whatever this phone had)
    #expect(ask(share(.on, has: 1), answered: true, quiet: false) == nil)
    #expect(ask(share(.on, has: 2), answered: true) == nil)
    #expect(ask(share(.on, has: nil), answered: true) == nil)         // (a hub from before: as before)
    #expect(ask(share(.on, has: 2, asks: 3), answered: true) == nil)  // (words this app doesn't have are never put)
}

@Test func whoeverTurnedSharingOffIsNotAskedAgain() {
    #expect(ask(share(.off, has: 1), answered: true) == nil)
    #expect(ask(share(.off, has: 0), answered: true) == nil)
    // (an older no of somebody the hub gives no `rig_sharing`: an answer that isn't a yes)
    #expect(ask(share(nil, has: 1)) == nil)
    // (and this phone's own no stands, whatever the hub says it has)
    #expect(ask(share(nil, has: 0), answered: true, saidNo: true) == nil)
    #expect(ask(share(.unasked, has: 0), answered: true, saidNo: true) == nil)
}

@Test func aYesKeptAsItWasIsNotAskedAgainAndNothingElseIsHeldBack() {
    let old = share(.on, has: 1)
    #expect(old.isYesToOldWords && !old.isYesToNewWords)
    #expect(ask(old, answered: true, keptOld: true) == nil)
    // (what the iPhone still lacks of that yes is said as before)
    var lacking = share(.on, has: 1)
    lacking.location = .granted
    #expect(ask(lacking, answered: true, keptOld: true, always: false) == .always)
    // (somebody with no answer is asked the whole question, whatever this phone kept)
    #expect(ask(share(.unasked, has: 0), keptOld: true) == .share)
    #expect(share(.on, has: nil).isYesToNewWords == false)          // (a hub from before keeps no route)
}

@Test func anAnswerEndsTheQuestionAtOnceAndTheNewWordsStay() {
    var mine = share(.on, has: 1)
    #expect(mine.version == 2)
    mine.agreed(nil, consent: .on, asOf: start, at: start)
    #expect(!mine.isNewWordingDue && mine.knowsNewWords && mine.isYesToNewWords)
    mine.heard(consent: .on, wording: SharingWording(asks: 2, has: 1), asOf: start - 5)     // (read before the answer)
    #expect(!mine.isNewWordingDue)
    #expect(share(.on, has: nil).version == nil)
}

/// Refuses the field, as a hub from before does.
private actor HubFromBefore: ClientTransport {
    var sent: [[String: Any]] = []
    var keys: [Set<String>] { sent.map { Set($0.keys) } }

    func send(_: HTTPRequest, body: HTTPBody?, baseURL _: URL, operationID _: String) async throws -> (HTTPResponse, HTTPBody?) {
        let data = try await Data(collecting: body!, upTo: 65536)
        let said = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        sent.append(said)
        let headers: HTTPFields = [.contentType: "application/json"]
        if said["version"] != nil {
            return (HTTPResponse(status: .badRequest, headerFields: headers), HTTPBody(#"{"error": {"code": "invalid_request", "message": "x"}}"#))
        }
        return (HTTPResponse(status: .ok, headerFields: headers), HTTPBody(#"{"rig_sharing": "off", "my_rig": null, "server_time": 1700000000}"#))
    }
}

@Test func aHubThatRefusesTheVersionIsToldWithoutIt() async throws {
    let old = HubFromBefore()
    let client = HubClient(hub: hub, credential: FixedToken("a-token"), transport: old)
    #expect(try await client.rigSharing(false, version: 2).consent == .off)
    #expect(await old.keys == [["on", "version"], ["on"]])
}

@Test func theBoardSaysWhatIsAskedAndThatTheRigLeftWithoutThem() async throws {
    var snapshot: [String: Any] = ["incidents": [Any](), "units": [Any](), "alarms": [Any](), "server_time": 1_700_000_000, "epoch": NSNull(), "rev": "0a1b2c3d4e5f6a7b"]
    snapshot["sharing_wording"] = ["asks": 2, "has": 1]
    snapshot["my_rig"] = ["unit_id": "7", "name": "E99", "share": true, "this_phone": true, "reason": "on_call", "by": "choice", "left_behind": true]
    let board = try await FakeHub(200, try JSONSerialization.data(withJSONObject: snapshot)).client().board()
    #expect(board.sharingWording == SharingWording(asks: 2, has: 1))
    #expect(board.myRig?.isLeftBehind == true)
    // (a shape of it this version can't read takes neither the calls nor the page)
    snapshot["sharing_wording"] = ["asks": "two"]
    #expect(try await FakeHub(200, try JSONSerialization.data(withJSONObject: snapshot)).client().board().sharingWording == nil)
}

@Test func leftBehindIsOverWithTheFirstPlaceTheHubStops() {
    var mine = RigShare()
    var rig = MyRig(unit: "E99", isShared: true, isThisPhone: true, reason: "on_call")
    (rig.isChoice, rig.isLeftBehind) = (true, true)
    mine.heard(rig, at: start)
    #expect(mine.isSending)
    mine.answered(share: false, reason: "not_on_call", at: start + 10)
    #expect(mine.rig?.isLeftBehind == false && mine.wantsBoard)
}
