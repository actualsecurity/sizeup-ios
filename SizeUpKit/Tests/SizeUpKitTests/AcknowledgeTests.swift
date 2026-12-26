import Foundation
import SizeUpAPI
import Synchronization
import Testing
@testable import SizeUpKit

/// Keeps what was sent and answers as told.
private final class NoticeHub: CrewHub {
    struct State { var outcome: Outbox.Outcome = .taken(at: .now), isDown = false, isAckDown = false, sent: [Statement] = [], person = "me" }
    let state = Mutex(State())
    func set(_ change: @Sendable (inout State) -> Void) { state.withLock { change(&$0) } }
    var sent: [Statement] { state.withLock { $0.sent } }

    func coming(to _: String) async throws(HubFailure) -> Coming { throw .notServed }
    func roster() async throws(HubFailure) -> Roster { throw .notServed }
    func person() async throws(HubFailure) -> String? {
        let (person, isDown) = state.withLock { ($0.person, $0.isDown) }
        if isDown { throw .unreachable }
        return person
    }
    func send(_ change: Outbox.Change) async throws(HubFailure) -> HubClient.Reply {
        let (outcome, isDown) = state.withLock { state in
            state.sent.append(change.statement)
            if case .acknowledge = change.statement, state.isAckDown { return (state.outcome, true) }
            return (state.outcome, state.isDown)
        }
        if isDown { throw .unreachable }
        return .init(outcome: outcome, last: change.count, standing: nil)
    }
}

@MainActor private final class Said {
    var unsent = 0, callNow = 0, takenBack = 0
    var words: [Crew.Phone.Acknowledging] = []
}

private final class Kept: OutboxStore {
    let state = Mutex<Outbox?>(nil)
    func read() throws -> Outbox? { state.withLock { $0 } }
    func write(_ outbox: Outbox) throws { state.withLock { $0 = outbox } }
}

@MainActor private func crew(_ hub: NoticeHub, _ said: Said, _ store: Kept? = nil) -> Crew {
    Crew(hub: hub, store: store, phone: .init(stayAwake: { _ in }, rest: {}, tellUnsent: { said.unsent += 1 }, takeBack: { said.takenBack += 1 },
                                              tellCallNow: { said.callNow += 1 }, tellAcknowledgement: { said.words.append($0) }),
         settling: .zero, spacing: .milliseconds(20))
}

/// Reads who the person is, as the app does while it is on screen.
@MainActor private func look(_ crew: Crew) async {
    let looking = Task { await crew.followRoster() }
    for _ in 0..<50 { try? await Task.sleep(for: .milliseconds(10)) }
    looking.cancel()
}

private func notice(_ changes: [String: Any] = [:]) throws -> SizeUp {
    var json = try fixture("Incident")
    json.merge(["id": "7", "notice": true, "emergency": false, "status": "open"].merging(changes) { $1 }) { $1 }
    json["acknowledged"] = changes["acknowledged"]
    return SizeUp(try JSONDecoder().decode(Components.Schemas.Incident.self, from: JSONSerialization.data(withJSONObject: json)), asOf: 1000)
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

    @Test func whoThePersonIsOutlivesTheAppAndNeverPassesToAnother() async throws {
        let hub = NoticeHub(), store = Kept()
        let first = crew(hub, Said(), store)
        await look(first)
        #expect(first.person == "me")
        hub.set { $0.isDown = true }
        first.say(seen)
        // (the app is started again with no signal: known at once, and what waits is still a row)
        let second = crew(hub, Said(), store)
        second.readKept()
        let call = try notice()
        #expect(second.person == "me" && second.isNew(call) && second.unsent(.notice("7")) != nil)
        second.forget()
        let third = crew(hub, Said(), store)
        third.readKept()
        #expect(third.person == nil && !third.isNew(call))
        hub.set { ($0.isDown, $0.person) = (false, "other") }
        await look(third)
        #expect(third.person == "other" && third.isNew(call))
    }

    @Test func theAlertOfANoticeAsksForNoAnswerBeforeAnythingIsKnown() throws {
        let crew = crew(NoticeHub(), Said())
        #expect(crew.asks("7", read: nil, alertSaysNotice: true) == .acknowledge)
        #expect(try crew.asks("7", read: notice(), alertSaysNotice: true) == .acknowledge)
        #expect(crew.asks("7", read: nil, alertSaysNotice: false) == .answers)
        // (it is a call by now)
        #expect(try crew.asks("7", read: notice(["notice": false]), alertSaysNotice: true) == .answers)
        #expect(try crew.asks("7", read: notice(["status": "closed"]), alertSaysNotice: true) == .nothing)
    }

    @Test func oneRefusedAsClosedIsToldAndOneFromAnAlertThatWaitsSaysSo() async {
        let hub = NoticeHub(), said = Said(), crew = crew(hub, said)
        hub.set { $0.isDown = true }
        await crew.acknowledgeFromAlert("7")
        #expect(said.words == [.waiting(.unreachable)] && said.unsent == 0)
        hub.set { ($0.isDown, $0.outcome) = (false, .closed) }
        _ = await crew.send(.notice("7"))
        #expect(said.words == [.waiting(.unreachable), .closed, .sent] && crew.lost == [.notice("7")] && crew.wasClosed(.notice("7")))
    }

    @Test func aWaitingAcknowledgementKeepsNoWordAboutAnswersUp() async {
        let hub = NoticeHub(), said = Said(), crew = crew(hub, said)
        hub.set { $0.isDown = true }
        crew.say(seen)
        crew.seen(.duty)
        #expect(said.takenBack == 1)
    }

    @Test func anAnswerSentWhileAnAcknowledgementWaitsTakesItsWordBack() async {
        let hub = NoticeHub(), said = Said(), crew = crew(hub, said)
        hub.set { $0.isAckDown = true }
        crew.say(seen)
        #expect(await crew.tell(.answer(.toScene, call: "8")) == .sent)
        #expect(said.takenBack == 1)
    }

    @Test func oneTooOldIsNeverToldAsAnAnswerThatWasLost() async {
        let hub = NoticeHub(), said = Said(), store = Kept()
        var old = Outbox()
        old.say(seen, at: Tap(boot: "b", clock: 0, wall: .distantPast))
        try? store.write(old)
        let first = crew(hub, said, store)
        first.readKept()
        try? store.write(old)
        await crew(hub, said, store).sendWaiting()
        #expect(said.unsent == 0 && hub.sent.isEmpty)
        // (the word that it waits goes with it)
        #expect(said.words == [.sent, .sent])
    }

    @Test func theWordThatItIsACallGoesOnceItIsAnswered() async {
        let hub = NoticeHub(), crew = crew(hub, Said())
        hub.set { $0.outcome = .notANotice }
        _ = await crew.tell(seen)
        crew.say(.answer(.toScene, call: "7"))
        #expect(crew.lost.isEmpty)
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
        for (code, expected) in [("not_notice", Outbox.Outcome.notANotice), ("call_closed", .closed)] {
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
