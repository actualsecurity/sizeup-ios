import Foundation
import Synchronization
import Testing
@testable import SizeUpKit
import SizeUpLock

private let now = 100_000.0

/// A call as the hub lists it: `age` in seconds when it answers.
private struct Made {
    var id = "7", age = 60.0, source = "CAD feed", status = "active"
    var emergency = false, notice = false
}

private final class AutoHub: QuickHub, CrewHub {
    struct State {
        var calls = [Made()]
        var isOn = true, isDown = false, isSendDown = false
        /// What the hub has of the person's own, by call: the word, and whether an automation sent it.
        var mine: [String: (status: String, to: String?, isAuto: Bool)] = [:]
        var outcome: Outbox.Outcome?
        var sent: [Outbox.Change] = []
    }
    let state = Mutex(State())
    func set(_ change: @Sendable (inout State) -> Void) { state.withLock { change(&$0) } }
    var sent: [Statement] { state.withLock { $0.sent.map(\.statement) } }
    var autos: [Bool] { state.withLock { $0.sent.map { $0.isAuto == true } } }

    private func up() throws(HubFailure) { if state.withLock({ $0.isDown }) { throw .unreachable } }

    private func list() throws -> [String: Any] {
        let call = try fixture("Incident")
        let calls = state.withLock { $0.calls }.map {
            call.merging(["id": $0.id, "created_at": now - $0.age, "source": $0.source, "status": $0.status, "emergency": $0.emergency, "notice": $0.notice]) { $1 }
        }
        return ["incidents": calls, "units": [Any](), "alarms": [Any](), "server_time": now, "epoch": NSNull(), "rev": "0a1b2c3d4e5f6a7b"]
    }

    func board() async throws(HubFailure) -> HubClient.Board {
        try up()
        do { return try await FakeHub(200, JSONSerialization.data(withJSONObject: list())).client().board() } catch { throw .unexpected }
    }

    func sizeUp(_ id: String) async throws(HubFailure) -> SizeUp {
        guard let call = try await board().calls.first(where: { $0.id == id }) else { throw .noSuchCall }
        return call
    }

    func takesAutoAnswers() async throws(HubFailure) -> Bool {
        try up()
        return state.withLock { $0.isOn }
    }

    func coming(to id: String) async throws(HubFailure) -> Coming {
        try up()
        do {
            var json = try fixture("ResponseList")
            if let mine = state.withLock({ $0.mine[id] }) {
                var one = (json["items"] as! [[String: Any]])[0]
                (one["status"], one["to"], one["auto"]) = (mine.status, mine.to ?? NSNull(), mine.isAuto)
                json["mine"] = one
            } else { json["mine"] = NSNull() }
            return try await FakeHub(200, JSONSerialization.data(withJSONObject: json)).client().coming(to: id)
        } catch { throw .unexpected }
    }

    func roster() async throws(HubFailure) -> Roster { throw .notServed }

    func person() async throws(HubFailure) -> String? { nil }

    func send(_ change: Outbox.Change) async throws(HubFailure) -> HubClient.Reply {
        try up()
        if state.withLock({ $0.isSendDown }) { throw .busy }
        let outcome = state.withLock { state in
            state.sent.append(change)
            return state.outcome
        }
        return .init(outcome: outcome ?? .taken(at: nil), last: nil, standing: nil)
    }
}

private final class Kept: OutboxStore {
    private let kept = Mutex(Outbox())
    var outbox: Outbox { get { kept.withLock { $0 } } set { kept.withLock { $0 = newValue } } }
    func read() -> Outbox? { outbox }
    func write(_ new: Outbox) { outbox = new }
    /// As if what waits had been said `ago` seconds ago.
    func age(_ ago: TimeInterval, _ statement: Statement, isAuto: Bool) {
        var outbox = Outbox()
        let now = Tap.now
        outbox.say(statement, at: .init(boot: now.boot, clock: now.clock - ago, wall: now.wall - ago), isAuto: isAuto)
        self.outbox = outbox
    }
}

@MainActor private final class Phone {
    var told: [AutoAnswer.News] = []
    let hub = AutoHub(), store = Kept()
    private(set) lazy var crew = Crew(hub: hub, store: store, phone: .init(stayAwake: { _ in }, rest: {}, tellUnsent: {}, takeBack: {}, auto: { self.told.append($0) }),
                                      settling: .zero, spacing: .zero)
    private(set) lazy var actions = QuickActions(hub: hub, crew: crew) { true }
    /// The app ended and started again: only what was kept is left.
    func restarted() -> Phone {
        let next = Phone()
        next.store.outbox = store.outbox
        return next
    }
}

private let station = Statement.answer(.toStation, call: "7")

private func outcome(_ done: QuickActions.Done) -> AutoAnswer.Sent? {
    if case .answered(let sent, _, _) = done { sent } else { nil }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct AutoAnswerTests {
    @Test func theOneCallIsAnsweredAsAutomaticAndSaid() async {
        let phone = Phone()
        #expect(outcome(await phone.actions.answer(.toStation)) == .sent)
        #expect(phone.hub.sent == [station] && phone.hub.autos == [true])
        guard case .sent(.toStation, "7", let line) = phone.told.last else { Issue.record("not told"); return }
        #expect(!line.isEmpty)
    }

    @Test func switchedOffNothingIsAskedOrSent() async {
        let phone = Phone()
        phone.hub.set { $0.isOn = false }
        #expect(await phone.actions.answer(.toStation) == .autoOff)
        #expect(phone.hub.sent.isEmpty && phone.crew.allUnsent.isEmpty)
    }

    @Test func onlyOurOpenCallsOfTheLastHalfHourCount() async {
        let phone = Phone()
        for call in [Made(age: 31 * 60), Made(source: "manual"), Made(status: "closed"), Made(notice: true)] {
            phone.hub.set { $0.calls = [call] }
            #expect(await phone.actions.answer(.toStation) == .noCallToAnswer)
        }
        #expect(phone.hub.sent.isEmpty)
        for call in [Made(age: 29 * 60), Made(source: "60 Control page"), Made(source: "manual", emergency: true)] {
            phone.hub.set { $0.calls = [call]; $0.mine = [:] }
            #expect(outcome(await phone.actions.answer(.toStation)) == .sent)
        }
    }

    @Test func withTwoItAsksAndNeverGuesses() async {
        let phone = Phone()
        phone.hub.set { $0.calls = [Made(), Made(id: "8", age: 600)] }
        guard case .which(let words) = await phone.actions.answer(.toStation) else { Issue.record("didn't ask"); return }
        #expect(words.count == 2 && Set(words).count == 2 && phone.hub.sent.isEmpty)
        #expect(outcome(await phone.actions.answer(.toStation, chosen: words[1])) == .sent)
        #expect(phone.hub.sent == [.answer(.toStation, call: "8")])
    }

    /// The picked one has gone by the time the answer comes: not to the other one instead.
    @Test func aChoiceThatIsGoneSendsNothing() async {
        let phone = Phone()
        phone.hub.set { $0.calls = [Made(), Made(id: "8", age: 600)] }
        guard case .which(let words) = await phone.actions.answer(.toStation) else { Issue.record("didn't ask"); return }
        phone.hub.set { $0.calls = [Made()] }
        #expect(await phone.actions.answer(.toStation, chosen: words[1]) == .noCallToAnswer)
        #expect(phone.hub.sent.isEmpty)
    }

    @Test func arrivedFollowsAnAutomaticComingAtAnyAge() async {
        let phone = Phone()
        phone.hub.set { $0.calls = [Made(age: 3600)]; $0.mine = ["7": ("responding", "station", true)] }
        #expect(await phone.actions.answer(.toStation) == .noCallToAnswer)
        #expect(outcome(await phone.actions.answer(.arrived)) == .sent)
        // Not after a coming said by hand, and not with nothing said.
        phone.hub.set { $0.mine = ["7": ("responding", "station", false)]; $0.sent = [] }
        #expect(await phone.actions.answer(.arrived) == .noCallToAnswer)
        phone.hub.set { $0.mine = [:] }
        #expect(await phone.actions.answer(.arrived) == .noCallToAnswer)
        #expect(phone.hub.sent.isEmpty)
    }

    @Test func anAnswerByHandIsNeverReplaced() async {
        let phone = Phone()
        phone.hub.set { $0.mine = ["7": ("not_coming", nil, false)] }
        #expect(outcome(await phone.actions.answer(.toStation)) == .refused(.byHand))
        // One that still waits on this phone counts too, also after a restart.
        phone.hub.set { $0.mine = [:]; $0.isSendDown = true }
        phone.crew.say(.answer(.notComing, call: "7"))
        #expect(outcome(await phone.actions.answer(.toStation)) == .refused(.byHand))
        #expect(outcome(await phone.restarted().actions.answer(.toStation)) == .refused(.byHand))
        #expect(phone.crew.unsent(.call("7")) == .answer(.notComing, call: "7") && phone.hub.sent.isEmpty)
    }

    @Test func aHandAnswerReplacesAnAutomaticOneThatWaits() async {
        let phone = Phone()
        phone.hub.set { $0.isSendDown = true }
        #expect(outcome(await phone.actions.answer(.toStation)) == .waiting(why: .busy))
        #expect(phone.crew.isAutomatic("7"))
        phone.crew.say(.answer(.notComing, call: "7"))
        #expect(!phone.crew.isAutomatic("7"))
        phone.hub.set { $0.isSendDown = false }
        _ = await phone.crew.sendWaiting()
        #expect(phone.hub.sent == [.answer(.notComing, call: "7")] && phone.hub.autos == [false])
    }

    /// The same word said by hand while the hub has the automation's: it still goes, as the person's own.
    @Test func theSameWordFromAnAlertIsStillSentByHand() async {
        let phone = Phone()
        phone.hub.set { $0.mine = ["7": ("responding", "station", true)] }
        await phone.crew.answerFromAlert(.toStation, call: "7")
        #expect(phone.hub.sent == [station] && phone.hub.autos == [false])
    }

    @Test func withNoSignalItWaitsAndGoesWithItsAge() async {
        let phone = Phone()
        phone.hub.set { $0.isSendDown = true }
        #expect(outcome(await phone.actions.answer(.toStation)) == .waiting(why: .busy))
        #expect(phone.told.contains { if case .waiting = $0 { true } else { false } })
        phone.hub.set { $0.isSendDown = false }
        phone.store.age(600, station, isAuto: true)
        let next = phone.restarted()
        next.hub.set { $0.calls = [Made(age: 700)] }
        #expect(await next.crew.sendWaiting() == nil)
        #expect(next.hub.autos == [true] && abs(next.hub.state.withLock { $0.sent[0].tap.age(at: .now) } - 600) < 5)
    }

    @Test func oneThatWaitedPastTheRulesIsDroppedAndSaid() async {
        let cases: [(AutoAnswer.Refusal, @Sendable (inout AutoHub.State) -> Void)] = [
            (.tooOld, { $0.calls = [Made(age: 31 * 60)] }),
            (.closed, { $0.calls = [Made(status: "closed")] }),
            (.closed, { $0.calls = [] }),
            (.notice, { $0.calls = [Made(notice: true)] }),
            (.notOurs, { $0.calls = [Made(source: "manual")] }),
            (.byHand, { $0.mine = ["7": ("not_coming", nil, false)] }),
            (.off, { $0.isOn = false }),
        ]
        for (why, change) in cases {
            let phone = Phone()
            phone.store.age(60, station, isAuto: true)
            phone.hub.set(change)
            #expect(await phone.crew.sendWaiting() == nil)
            #expect(phone.hub.sent.isEmpty, "\(why)")
            guard case .dropped(let said, "7", _) = phone.told.last else { Issue.record("not told: \(why)"); continue }
            #expect(said == why)
            #expect(phone.crew.lost.isEmpty)                      // (not the word for an answer by hand)
        }
    }

    @Test func whileTheRulesCantBeReadItWaits() async {
        let phone = Phone()
        phone.store.age(60, station, isAuto: true)
        phone.hub.set { $0.isDown = true }
        #expect(await phone.crew.sendWaiting() != nil)
        #expect(phone.crew.unsent(.call("7")) == station && phone.hub.sent.isEmpty && phone.told.isEmpty)
    }

    @Test func withNoSignalAtTheAskingNothingIsKept() async {
        let phone = Phone()
        phone.hub.set { $0.isDown = true }
        #expect(await phone.actions.answer(.toStation) == .cannotRead(.unreachable))
        #expect(phone.crew.allUnsent.isEmpty)
    }

    @Test func theHubsNoIsFinal() async {
        let refusals: [(Outbox.Outcome, AutoAnswer.Refusal)] = [
            (.other(at: nil, now: .now), .byHand), (.other(at: .distantPast, now: .now), .byHand),
            (.notTaken, .notTaken), (.closed, .closed), (.refused, .off),
        ]
        for (answer, why) in refusals {
            let phone = Phone()
            phone.hub.set { $0.outcome = answer }
            #expect(outcome(await phone.actions.answer(.toStation)) == .refused(why))
            _ = await phone.crew.sendWaiting()
            #expect(phone.hub.sent.count == 1 && phone.crew.allUnsent.isEmpty && phone.crew.lost.isEmpty, "\(why)")
        }
    }

    @Test func undoTakesItBack() async {
        let phone = Phone()
        _ = await phone.actions.answer(.toStation)
        await phone.crew.undo("7")
        #expect(phone.hub.sent == [station, .withdraw(call: "7")] && phone.hub.autos == [true, false])
        #expect(phone.told.last == .undone(call: "7"))
        #expect(phone.crew.mine("7") == nil && phone.crew.allUnsent.isEmpty)
        // While it waits to be taken back, nothing is shown as said.
        phone.hub.set { $0.isSendDown = true }
        await phone.crew.undo("7")
        #expect(phone.crew.mine("7") == nil && phone.crew.unsent(.call("7")) == .withdraw(call: "7"))
    }

    /// Before it has gone, after the app was ended: the withdrawal goes, and the answer never does.
    @Test func undoOfOneThatWaits() async {
        let phone = Phone()
        phone.store.age(60, station, isAuto: true)
        await phone.crew.undo("7")
        #expect(phone.hub.sent == [.withdraw(call: "7")])
    }

    @Test func undoNeverTouchesAnAnswerByHand() async {
        let phone = Phone()
        phone.hub.set { $0.isSendDown = true }
        phone.crew.say(.answer(.notComing, call: "7"))
        await phone.crew.undo("7")
        #expect(phone.crew.unsent(.call("7")) == .answer(.notComing, call: "7"))
        // And at the hub, where only it knows: its no is the end of it.
        let other = Phone()
        other.hub.set { $0.outcome = .other(at: .distantPast, now: .now) }
        await other.crew.undo("7")
        _ = await other.crew.sendWaiting()
        #expect(other.hub.sent.count == 1 && other.told.last == .notUndone(.byHand, call: "7"))
    }

    /// Missing from the list may mean the person took it back on another phone.
    @Test func anAutomaticAnswerIsNotSentAgainWhenTheHubNoLongerHasIt() async {
        var outbox = Outbox()
        outbox.say(station, isAuto: true)
        outbox.heard(.taken(at: .now), of: outbox.changes[0], last: nil)
        let isAgain = outbox.saw(.call("7"), at: nil, last: nil)
        #expect(!isAgain && outbox.changes.isEmpty)
    }

    @Test func theRequestSaysItIsAutomaticAndTheHubsRefusalIsTold() async throws {
        var outbox = Outbox()
        outbox.say(station, isAuto: true)
        let fake = try FakeHub(409, JSONSerialization.data(withJSONObject: ["error": ["code": "auto_not_allowed", "message": "x"]]))
        #expect(try await fake.client().send(outbox.changes[0]).outcome == .notTaken)
        var said = try #require(try JSONSerialization.jsonObject(with: await fake.sent) as? [String: Any])
        #expect(said["auto"] as? Bool == true && said["status"] as? String == "responding" && said["to"] as? String == "station")
        outbox.say(.withdraw(call: "7"))
        _ = try await fake.client().send(outbox.changes[0])
        said = try #require(try JSONSerialization.jsonObject(with: await fake.sent) as? [String: Any])
        #expect(said["status"] as? String == "withdrawn" && said["auto"] == nil && said["to"] == nil)
        // By hand, the field is left out.
        outbox.say(station)
        _ = try await fake.client().send(outbox.changes[0])
        said = try #require(try JSONSerialization.jsonObject(with: await fake.sent) as? [String: Any])
        #expect(said["auto"] == nil)
        let closed = try FakeHub(409, JSONSerialization.data(withJSONObject: ["error": ["code": "call_closed", "message": "x"]]))
        #expect(try await closed.client().send(outbox.changes[0]).outcome == .closed)
    }

    @Test func aWaitingUndoIsNoAnswerOnTheCard() {
        let taken: CardAnswer? = CardAnswer.known(unsent: nil, isWithdrawn: true, isStuck: false, mine: .toStation, coming: 2, isRead: true) { "\($0)" }
        #expect(taken == CardAnswer(mine: nil, words: nil, coming: 2))
        // With nothing read too, over the card that is up.
        var call = LockedCall(id: "7", type: "Alarm", address: "", isEmergency: false, opened: now)
        (call.answer, call.isGoing) = ("To station", true)
        let card = LockedCard(calls: [call], more: 0, asOf: now, alarm: nil, declined: [:])
        let new = card.saying("7", taken!)
        #expect(new?.calls[0].answer == "" && new?.calls[0].isGoing == false)
        #expect(card.saying("8", taken!) == nil && new?.saying("7", taken!) == nil)
    }

    @Test func undoAndAShortcutsAnswerAreSaidForTheCardBeforeTheyGo() async {
        let phone = Phone()
        var heard: [Int] = []
        phone.crew.saidNotByHand = { heard.append(phone.hub.sent.count) }
        _ = await phone.actions.answer(.toStation)
        await phone.crew.undo("7")
        #expect(heard == [0, 1])
    }

    @Test func undoWithNoSignalIsSaid() async {
        let phone = Phone()
        _ = await phone.actions.answer(.toStation)
        phone.hub.set { $0.isSendDown = true }
        await phone.crew.undo("7")
        #expect(phone.told.last == .undoWaiting(call: "7") && phone.crew.isWithdrawing("7"))
        // The next automation isn't told it was answered by hand.
        phone.hub.set { $0.isSendDown = false }
        #expect(outcome(await phone.actions.answer(.toStation)) == .refused(.undone))
        _ = await phone.crew.sendWaiting()
        #expect(phone.told.last == .undone(call: "7") && phone.hub.sent.last == .withdraw(call: "7"))
    }

    @Test func anAutomaticAnswerKeepsTheWordOfALostOneByHand() {
        var outbox = Outbox()
        outbox.say(station)
        outbox.heard(.refused, of: outbox.changes[0], last: nil)
        outbox.say(station, isAuto: true)
        #expect(outbox.lost == [.call("7")])
        outbox.say(station)
        #expect(outbox.lost.isEmpty)
    }

    @Test func anAnswerByHandTakesTheNoticeAway() {
        let phone = Phone()
        phone.crew.say(.answer(.notComing, call: "7"))
        #expect(phone.told == [.byHand(call: "7")])
    }
}
