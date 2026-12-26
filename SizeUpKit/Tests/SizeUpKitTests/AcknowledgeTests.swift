import Foundation
import Synchronization
import Testing
@testable import SizeUpKit

/// Keeps what was sent and answers as told.
private final class NoticeHub: CrewHub {
    struct State { var outcome: Outbox.Outcome = .taken(at: .now), isDown = false, sent: [Statement] = [] }
    let state = Mutex(State())
    func set(_ change: @Sendable (inout State) -> Void) { state.withLock { change(&$0) } }
    var sent: [Statement] { state.withLock { $0.sent } }

    func coming(to _: String) async throws(HubFailure) -> Coming { throw .notServed }
    func roster() async throws(HubFailure) -> Roster { throw .notServed }
    func person() async throws(HubFailure) -> String? { "me" }
    func send(_ change: Outbox.Change) async throws(HubFailure) -> HubClient.Reply {
        let (outcome, isDown) = state.withLock { state in
            state.sent.append(change.statement)
            return (state.outcome, state.isDown)
        }
        if isDown { throw .unreachable }
        return .init(outcome: outcome, last: change.count, standing: nil)
    }
}

@MainActor private final class Said { var unsent = 0, callNow = 0 }

@MainActor private func crew(_ hub: NoticeHub, _ said: Said) -> Crew {
    Crew(hub: hub, store: nil, phone: .init(stayAwake: { _ in }, rest: {}, tellUnsent: { said.unsent += 1 }, takeBack: {},
                                            tellCallNow: { said.callNow += 1 }), settling: .zero, spacing: .milliseconds(20))
}

private let seen = Statement.acknowledge(call: "7")

@MainActor @Suite(.timeLimit(.minutes(1))) struct AcknowledgeTests {
    @Test func itIsSentOnceHoweverOftenItIsPressedAndNeverTakesAnAnswersPlace() async {
        let hub = NoticeHub(), crew = crew(hub, Said())
        hub.set { $0.isDown = true }
        crew.say(.answer(.toScene, call: "7"))
        crew.say(seen)
        crew.say(seen)
        #expect(crew.allUnsent == [.call("7"), .notice("7")])
        hub.set { $0.isDown = false }
        #expect(await crew.tell(seen) == .sent)
        crew.say(seen)
        #expect(crew.unsent(.notice("7")) == nil && crew.mine("7") == .toScene)
        #expect(hub.sent.filter { $0 == seen }.count == 1)
    }

    @Test func onlyABecomingACallIsTold() async {
        for (outcome, isTold) in [(Outbox.Outcome.notANotice, true), (.refused, false)] {
            let hub = NoticeHub(), said = Said(), crew = crew(hub, said)
            hub.set { $0.outcome = outcome }
            _ = await crew.tell(seen)
            #expect(crew.lost == (isTold ? [.notice("7")] : []))
            #expect(said.callNow == (isTold ? 1 : 0) && said.unsent == 0)
            #expect(crew.unsent(.notice("7")) == nil)
        }
    }

    @Test func theAlertOfANoticeSaysSo() {
        for (category, isNotice) in [("notice", true), ("call", false)] {
            let alert = PushAlert(title: "t", body: "b", userInfo: ["aps": ["category": category], "sizeup": ["v": 1, "id": "a", "kind": "dispatch", "at": 1.0]])
            #expect(alert?.isNotice == isNotice)
        }
    }

    @Test func oneTooOldToSendIsDroppedWithoutAWord() {
        var outbox = Outbox()
        outbox.say(seen, at: Tap(boot: "b", clock: 0, wall: .distantPast))
        outbox.dropOld(at: Tap(boot: "b", clock: Outbox.limit + 1, wall: .now))
        #expect(outbox.changes.isEmpty && outbox.lost.isEmpty && !outbox.isSaid(.notice("7")))
    }

    @Test func theHubsWordsForANoticeThatIsACallNow() async throws {
        for (code, expected) in [("not_notice", Outbox.Outcome.notANotice), ("call_closed", .refused)] {
            var outbox = Outbox()
            outbox.say(seen)
            let hub = try FakeHub(409, JSONSerialization.data(withJSONObject: ["error": ["code": code, "message": "x"]])).client()
            #expect(try await hub.send(outbox.changes[0]).outcome == expected)
        }
        var outbox = Outbox()
        outbox.say(seen)
        let taken = try FakeHub(200, JSONSerialization.data(withJSONObject: fixture("AcknowledgementResult"))).client()
        guard case .taken = try await taken.send(outbox.changes[0]).outcome else { Issue.record("not taken"); return }
    }
}
