import Foundation
import SizeUpAPI
import Synchronization
import Testing
@testable import SizeUpKit

/// A hub that keeps what it is sent, unless a test has it do otherwise.
private final class TinyHub: CrewHub {
    struct State {
        var mine: [String: Any]?
        var isDown = false, isClosed = false, isBehind = false, isSlow = false
        var sent: [Outbox.Change] = []
        var reads = 0
    }
    private let state = Mutex(State())
    func set(_ change: @Sendable (inout State) -> Void) { state.withLock { change(&$0) } }
    var sent: [Statement] { state.withLock { $0.sent.map(\.statement) } }
    var reads: Int { state.withLock { $0.reads } }

    func coming(to call: String) async throws(HubFailure) -> Coming {
        let (isDown, mine) = state.withLock { state in
            state.reads += 1
            return (state.isDown, state.isBehind ? nil : state.mine.flatMap { try? JSONSerialization.data(withJSONObject: $0) })
        }
        if isDown { throw .busy }
        do {
            var json = try fixture("ResponseList")
            json["mine"] = try mine.map { try JSONSerialization.jsonObject(with: $0) } ?? NSNull()
            return try await FakeHub(200, JSONSerialization.data(withJSONObject: json)).client().coming(to: call)
        } catch { throw .unexpected }
    }

    func roster() async throws(HubFailure) -> Roster { throw .notServed }

    func send(_ change: Outbox.Change) async throws(HubFailure) -> HubClient.Reply {
        let (isDown, isClosed, isSlow) = state.withLock { state in
            state.sent.append(change)
            return (state.isDown, state.isClosed, state.isSlow)
        }
        if isSlow { try? await Task.sleep(for: .milliseconds(150)) }
        if isDown { throw .busy }
        if isClosed { return .init(outcome: .refused, last: nil, standing: nil) }
        guard case .answer(let answer, _) = change.statement else { throw .unexpected }
        do {
            var json = try fixture("ResponseResult")
            let write = Components.Schemas.ResponseWrite(answer, seq: 1, age: 0)
            var mine = json["current"] as! [String: Any]
            mine["status"] = write.status.rawValue
            mine["to"] = write.to?.rawValue ?? NSNull()
            json["current"] = mine
            json["last_seq"] = change.count
            let kept = try JSONSerialization.data(withJSONObject: mine)
            state.withLock { $0.mine = try? JSONSerialization.jsonObject(with: kept) as? [String: Any] }
            return try await FakeHub(200, JSONSerialization.data(withJSONObject: json)).client().send(change)
        } catch { throw .unexpected }
    }
}

private final class Shelf: OutboxStore {
    struct State { var kept: Outbox?; var isLocked = false }
    let state = Mutex(State())
    func read() throws -> Outbox? { try state.withLock { if $0.isLocked { throw CocoaError(.fileReadNoPermission) }; return $0.kept } }
    func write(_ outbox: Outbox) throws { try state.withLock { if $0.isLocked { throw CocoaError(.fileReadNoPermission) }; $0.kept = outbox } }
}

@MainActor private func crew(_ hub: TinyHub, _ store: Shelf = Shelf(), phone: Crew.Phone? = nil) -> Crew {
    Crew(hub: hub, store: store, phone: phone ?? .none, settling: .milliseconds(400), spacing: .milliseconds(20))
}

@MainActor private func until(_ what: () -> Bool) async -> Bool {
    for _ in 0..<300 { if what() { return true }; try? await Task.sleep(for: .milliseconds(10)) }
    return false
}

private let toStation = Statement.answer(.toStation, call: "1"), standDown = Statement.answer(.notComing, call: "1")

@MainActor @Suite(.timeLimit(.minutes(1))) struct CrewTests {
    @Test func whatWasSaidOutlivesTheApp() async throws {
        let hub = TinyHub(), store = Shelf()
        crew(hub, store).say(toStation)                          // killed before it was sent
        let next = crew(hub, store), delivery = Task { await next.deliver() }
        #expect(await until { hub.sent == [toStation] && next.unsent(.call("1")) == nil })
        #expect(next.mine("1") == .toStation)
        #expect(store.state.withLock { $0.kept?.count } == 1)
        delivery.cancel()
    }

    @Test func whatWasSaidBeforeTheKeychainOpensIsKeptToo() async {
        let hub = TinyHub(), store = Shelf()
        crew(hub, store).say(.answer(.arrived, call: "2"))
        store.state.withLock { $0.isLocked = true }
        let next = crew(hub, store)
        next.say(toStation)
        store.state.withLock { $0.isLocked = false }
        next.say(.answer(.toScene, call: "3"))
        #expect(next.allUnsent == [.call("2"), .call("1"), .call("3")])
        #expect(store.state.withLock { $0.kept?.count } == 3)
    }

    /// The hub's list may be a moment behind what it just took.
    @Test func aListThatIsBehindChangesNothing() async {
        let hub = TinyHub(), crew = crew(hub)
        let tasks = [Task { await crew.follow("1") }, Task { await crew.deliver() }]
        #expect(await until { crew.coming["1"] != nil })
        hub.set { $0.isBehind = true }
        crew.say(standDown)
        #expect(await until { hub.sent.count == 1 && crew.unsent(.call("1")) == nil })
        let reads = hub.reads
        crew.hear(call: "1")
        #expect(await until { hub.reads > reads })
        try? await Task.sleep(for: .milliseconds(20))
        #expect(crew.mine("1") == .notComing)
        hub.set { $0.isBehind = false }
        try? await Task.sleep(for: .milliseconds(700))
        #expect(crew.mine("1") == .notComing && hub.sent.count == 1)
        tasks.forEach { $0.cancel() }
    }

    /// Later than that, it was brought back from a copy.
    @Test func whatTheHubLostIsSentOnceMoreAndNoMore() async {
        let hub = TinyHub(), crew = crew(hub)
        let tasks = [Task { await crew.follow("1") }, Task { await crew.deliver() }]
        #expect(await until { crew.coming["1"] != nil })
        crew.say(standDown)
        #expect(await until { hub.sent.count == 1 })
        hub.set { $0.isBehind = true }
        #expect(await until { crew.hear(call: "1"); return hub.sent.count == 2 })
        for _ in 0..<40 { crew.hear(call: "1"); try? await Task.sleep(for: .milliseconds(20)) }
        #expect(hub.sent == [standDown, standDown])
        tasks.forEach { $0.cancel() }
    }

    @Test func aTakenAnswerShowsWithoutAList() async {
        let hub = TinyHub(), crew = crew(hub), delivery = Task { await crew.deliver() }
        crew.say(toStation)
        #expect(await until { crew.unsent(.call("1")) == nil })
        #expect(crew.mine("1") == .toStation && crew.coming.isEmpty)
        delivery.cancel()
    }

    @Test func aClosedCallsAnswerIsSaidToBeLost() async {
        let hub = TinyHub()
        var isTold = false
        let crew = crew(hub, phone: .init(stayAwake: { _ in }, rest: {}, tellUnsent: { isTold = true }, takeBack: { isTold = false }))
        let delivery = Task { await crew.deliver() }
        hub.set { $0.isClosed = true }
        crew.say(toStation)
        #expect(await until { crew.lost == [.call("1")] })
        try? await Task.sleep(for: .milliseconds(50))
        #expect(crew.mine("1") == nil && isTold)
        crew.seen(.call("1"))
        #expect(crew.lost.isEmpty && !isTold)
        delivery.cancel()
    }

    @Test func whatWasChangedMeanwhileIsNotSentFirst() async {
        let hub = TinyHub(), crew = crew(hub)
        hub.set { $0.isSlow = true }
        crew.say(.answer(.toScene, call: "9"))
        crew.say(toStation)
        let delivery = Task { await crew.deliver() }
        #expect(await until { hub.sent.count == 1 })
        crew.say(standDown)
        #expect(await until { crew.allUnsent.isEmpty })
        #expect(hub.sent == [.answer(.toScene, call: "9"), standDown])
        delivery.cancel()
    }

    @Test func signingOutLeavesNothingForTheNextPerson() async {
        let hub = TinyHub(), store = Shelf(), first = crew(hub, store)
        first.say(toStation)
        first.forget()
        #expect(first.leftUnsent && first.allUnsent.isEmpty)
        let next = crew(hub, store), delivery = Task { await next.deliver() }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(hub.sent.isEmpty && !next.leftUnsent)
        first.forget()
        #expect(!first.leftUnsent)                               // the next to sign out had sent everything
        delivery.cancel()
    }

    @Test func thePersonIsToldWhenThePhoneMayNotGoOn() async {
        let hub = TinyHub()
        var over: (@MainActor () -> Void)?, told = 0, takenBack = 0
        let crew = crew(hub, phone: .init(stayAwake: { over = $0 }, rest: {}, tellUnsent: { told += 1 }, takeBack: { takenBack += 1 }))
        crew.say(toStation)
        over?()
        #expect(told == 1 && takenBack == 0)
        let delivery = Task { await crew.deliver() }
        #expect(await until { takenBack == 1 })
        over?()
        #expect(told == 1)
        delivery.cancel()
    }

    @Test func aBadConnectionStillLetsThePersonAnswer() async {
        let hub = TinyHub(), crew = crew(hub)
        #expect(!crew.mayAnswer("1"))                            // the hub may not offer it
        hub.set { $0.isDown = true }
        let reading = Task { await crew.follow("1") }
        #expect(await until { crew.mayAnswer("1") })
        reading.cancel()
        let roster = Task { await crew.followRoster() }
        #expect(await until { !crew.mayAnswer("1") })            // it said that it doesn't
        roster.cancel()
    }

    @Test func aStormOfAnswersIsReadAtAnEvenPace() async {
        let hub = TinyHub()
        let crew = Crew(hub: hub, store: nil, phone: .none, settling: .zero, spacing: .milliseconds(200))
        let reading = Task { await crew.follow("1") }
        for _ in 0..<50 { crew.hear(call: "1"); try? await Task.sleep(for: .milliseconds(10)) }
        #expect((2...5).contains(hub.reads))
        reading.cancel()
    }
}
