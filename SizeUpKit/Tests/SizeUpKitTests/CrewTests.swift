import Foundation
import SizeUpAPI
import Synchronization
import Testing
@testable import SizeUpKit

/// A hub that keeps what it is sent, unless a test has it do otherwise.
private final class TinyHub: CrewHub {
    struct State {
        var mine: [String: Any]?
        var duty: [String: Any]?
        var isServingDuty = false
        var isDown = false, isClosed = false, isBehind = false, isSlow = false, isLocked = false
        var isHung = false, isSignedOut = false
        var isNewer = false
        var sent: [Outbox.Change] = []
        var reads = 0
    }
    /// Where those wait who ask while it is hung.
    let gate = Gate()
    private let state = Mutex(State())
    func set(_ change: @Sendable (inout State) -> Void) { state.withLock { change(&$0) } }
    var sent: [Statement] { state.withLock { $0.sent.map(\.statement) } }
    var reads: Int { state.withLock { $0.reads } }
    /// Of the last thing sent, how long ago it had been said.
    var age: TimeInterval { state.withLock { $0.sent.last?.tap.age(at: .now) ?? -1 } }

    func coming(to call: String) async throws(HubFailure) -> Coming {
        let (isDown, mine) = state.withLock { state in
            state.reads += 1
            return (state.isDown, state.isBehind ? nil : state.mine.flatMap { try? JSONSerialization.data(withJSONObject: $0) })
        }
        // (a request that doesn't give up when it is told to)
        if state.withLock({ $0.isHung }) { await gate.pass() }
        if isDown { throw .busy }
        do {
            var json = try fixture("ResponseList")
            json["mine"] = try mine.map { try JSONSerialization.jsonObject(with: $0) } ?? NSNull()
            return try await FakeHub(200, JSONSerialization.data(withJSONObject: json)).client().coming(to: call)
        } catch { throw .unexpected }
    }

    func roster() async throws(HubFailure) -> Roster {
        let (isServed, mine) = state.withLock { state in
            (state.isServingDuty, state.isBehind ? nil : state.duty.flatMap { try? JSONSerialization.data(withJSONObject: $0) })
        }
        guard isServed else { throw .notServed }
        do {
            var json = try fixture("DutyRoster")
            if let mine { json["mine"] = try JSONSerialization.jsonObject(with: mine) }          // (else: off, never changed)
            return try await FakeHub(200, JSONSerialization.data(withJSONObject: json)).client().roster()
        } catch { throw .unexpected }
    }

    func person() async throws(HubFailure) -> String? { nil }

    func send(_ change: Outbox.Change) async throws(HubFailure) -> HubClient.Reply {
        let (isDown, isClosed, isSlow) = state.withLock { state in
            state.sent.append(change)
            return (state.isDown, state.isClosed, state.isSlow)
        }
        if state.withLock({ $0.isLocked }) { throw .phoneLocked }
        if state.withLock({ $0.isSignedOut }) { throw .signInNeeded }
        if isSlow { try? await Task.sleep(for: .milliseconds(150)) }
        if isDown { throw .busy }
        if isClosed { return .init(outcome: .closed, last: nil, standing: nil) }
        // (something said on another phone a minute ago)
        if state.withLock({ $0.isNewer }) { return .init(outcome: .other(at: .now - 60, now: .now), last: nil, standing: nil) }
        guard case .answer(let answer, _, let getting) = change.statement else {
            do {
                var json = try fixture("DutyResult")
                json["last_seq"] = change.count
                let kept = try JSONSerialization.data(withJSONObject: json["current"]!)
                state.withLock { $0.duty = try? JSONSerialization.jsonObject(with: kept) as? [String: Any] }
                return try await FakeHub(200, JSONSerialization.data(withJSONObject: json)).client().send(change)
            } catch { throw .unexpected }
        }
        do {
            var json = try fixture("ResponseResult")
            let write = Components.Schemas.ResponseWrite(answer, getting: getting, seq: 1, age: 0)
            var mine = json["current"] as! [String: Any]
            mine["status"] = write.status.rawValue
            mine["to"] = write.to?.rawValue ?? NSNull()
            mine["place"] = write.place.map { ["id": $0, "name": "Example Engine Co. 1"] }
            mine["rig"] = write.rig.map { ["id": $0, "name": "E99"] }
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

@MainActor private func crew(_ hub: TinyHub, _ store: Shelf = Shelf(), phone: Crew.Phone? = nil, settling: Duration = .milliseconds(400)) -> Crew {
    Crew(hub: hub, store: store, phone: phone ?? .none, settling: settling, spacing: .milliseconds(20))
}

@MainActor private func until(_ what: () -> Bool) async -> Bool {
    for _ in 0..<300 { if what() { return true }; try? await Task.sleep(for: .milliseconds(10)) }
    return false
}

/// What the phone was made to say. `expire` is iOS taking back the time it gave.
@MainActor private final class Told {
    var said: [String] = [], awake = 0, wakes: [Bool] = []
    private var over: (@MainActor () -> Void)?
    func expire() { over?() }
    var phone: Crew.Phone {
        Crew.Phone(stayAwake: { self.over = $0; self.awake += 1 }, rest: { self.over = nil }, tellUnsent: { self.said.append("lost") },
                   takeBack: { self.said = [] }, tellWaiting: { self.said.append("waiting") }, tellClosed: { self.said.append("closed") },
                   wake: { self.wakes.append($0) })
    }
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
        // (within the time a list may be behind, however long a slow machine takes to read it)
        let hub = TinyHub(), crew = crew(hub, settling: .seconds(60))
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

    /// iOS may close the app before the person has read the notice.
    @Test func whatWasLostIsStillSaidAfterARestart() async {
        let hub = TinyHub(), store = Shelf(), first = crew(hub, store), sending = Task { await first.deliver() }
        hub.set { $0.isClosed = true }
        first.say(toStation)
        #expect(await until { store.state.withLock { $0.kept?.lost == [.call("1")] } })
        sending.cancel()

        var takenBack = 0
        let next = crew(hub, store, phone: .init(stayAwake: { _ in }, rest: {}, tellUnsent: {}, takeBack: { takenBack += 1 }))
        let delivery = Task { await next.deliver() }
        #expect(await until { next.lost == [.call("1")] })
        try? await Task.sleep(for: .milliseconds(50))
        #expect(takenBack == 0)
        next.seen(.call("1"))
        #expect(takenBack == 1 && store.state.withLock { $0.kept?.lost.isEmpty == true })
        delivery.cancel()
    }

    @Test func whatIsTooOldToSendIsSaidToBeLost() async {
        var old = Outbox()
        old.say(toStation, at: Tap(boot: "before", clock: 0, wall: .now.addingTimeInterval(-25 * 3600)))
        let hub = TinyHub(), store = Shelf()
        store.state.withLock { $0.kept = old }
        var told = 0
        let crew = crew(hub, store, phone: .init(stayAwake: { _ in }, rest: {}, tellUnsent: { told += 1 }, takeBack: {}))
        let delivery = Task { await crew.deliver() }
        #expect(await until { crew.lost == [.call("1")] })
        #expect(told == 1 && hub.sent.isEmpty && crew.allUnsent.isEmpty)
        delivery.cancel()
    }

    @Test func dutyTheHubLostIsSentOnceMore() async {
        let hub = TinyHub(), crew = crew(hub), on = Statement.duty(isOn: true, until: nil)
        hub.set { $0.isServingDuty = true }
        let tasks = [Task { await crew.followRoster() }, Task { await crew.deliver() }]
        #expect(await until { crew.roster != nil })
        crew.say(on)
        #expect(await until { hub.sent.count == 1 && crew.knownDuty != nil })
        hub.set { $0.isBehind = true }
        #expect(await until { crew.hear(call: nil); return hub.sent.count == 2 })
        #expect(hub.sent == [on, on])
        tasks.forEach { $0.cancel() }
    }

    /// Another of their phones may have moved them or given them more hours since this one looked.
    @Test func onlyWhatThePersonTouchedOfTheirDutyIsSent() async {
        let hub = TinyHub(), me = crew(hub), end = Date(timeIntervalSince1970: 1_767_300_000)
        hub.set { $0.isServingDuty = true }
        let delivery = Task { await me.deliver() }
        me.say(.duty(isOn: true, until: end, place: "a"))
        #expect(await until { hub.sent.count == 1 && me.unsent(.duty) == nil })
        me.stayOnDuty(at: "b")
        #expect(await until { hub.sent.count == 2 && me.unsent(.duty) == nil })
        me.stayOnDuty(until: end)
        #expect(await until { hub.sent.count == 3 && me.unsent(.duty) == nil })
        #expect(hub.sent.suffix(2) == [.duty(isOn: true, until: nil, place: "b"), .duty(isOn: true, until: end)])
        delivery.cancel()
        // Not at the hub yet: the one change that goes has both.
        let quiet = crew(TinyHub())
        quiet.say(.duty(isOn: true, until: end, place: "a"))
        quiet.stayOnDuty(at: "b")
        #expect(quiet.unsent(.duty) == .duty(isOn: true, until: end, place: "b") && quiet.isOnDuty(at: .now))
        quiet.stayOnDuty(until: end.addingTimeInterval(60))
        #expect(quiet.unsent(.duty) == .duty(isOn: true, until: end.addingTimeInterval(60), place: "b"))
        quiet.say(.duty(isOn: false, until: nil))
        #expect(!quiet.isOnDuty(at: .now))
    }

    @Test func oneBusyReplyIsNotWorthAWord() async {
        let hub = TinyHub(), crew = crew(hub)
        hub.set { $0.isDown = true }
        let delivery = Task { await crew.deliver() }
        crew.say(toStation)
        #expect(await until { hub.sent.count == 1 })
        try? await Task.sleep(for: .milliseconds(50))
        #expect(!crew.isStuck && crew.unsent(.call("1")) == toStation)
        crew.say(standDown)                                      // (tries at once)
        #expect(await until { crew.isStuck })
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
        let start = ContinuousClock.now
        let reading = Task { await crew.follow("1") }
        for _ in 0..<50 { crew.hear(call: "1"); try? await Task.sleep(for: .milliseconds(10)) }
        // One at once, then one for each 200 ms that really went by: a busy machine takes longer over the storm.
        let reads = hub.reads, most = 1 + Int((ContinuousClock.now - start) / .milliseconds(200))
        #expect(reads >= 2 && reads <= most)
        reading.cancel()
    }

    /// Tapped on the alert with no screen up: nothing else delivers it.
    @Test func anAnswerFromAnAlertIsAtTheHubWhenItReturns() async {
        let hub = TinyHub(), crew = crew(hub)
        await crew.answerFromAlert(.toScene, call: "1")
        #expect(hub.sent == [.answer(.toScene, call: "1")] && crew.allUnsent.isEmpty && crew.lost.isEmpty)
    }

    @Test(arguments: [true, false]) func anAnswerFromAnAlertThatDidNotGoSaysSo(isDown: Bool) async {
        let hub = TinyHub()
        hub.set { if isDown { $0.isDown = true } else { $0.isClosed = true } }
        var told = 0
        let phone = Crew.Phone(stayAwake: { _ in }, rest: {}, tellUnsent: { told += 1 }, takeBack: {})
        let crew = crew(hub, phone: phone)
        await crew.answerFromAlert(.toScene, call: "1")
        #expect(told == 1 && hub.sent.count == 1)
        // (not reached: it waits; refused, as for a closed call: it is gone, and shown as not recorded)
        #expect(crew.allUnsent == (isDown ? [.call("1")] : []) && crew.lost == (isDown ? [] : [.call("1")]))
    }

    /// Restarted and not unlocked since: neither the sign-in nor what waits can be read.
    @Test func anAnswerBeforeTheFirstUnlockSaysItIsNotRecorded() async {
        let hub = TinyHub(), store = Shelf()
        hub.set { $0.isLocked = true }
        store.state.withLock { $0.isLocked = true }
        var told = 0
        let phone = Crew.Phone(stayAwake: { _ in }, rest: {}, tellUnsent: { told += 1 }, takeBack: {})
        await crew(hub, store, phone: phone).answerFromAlert(.toScene, call: "1")
        #expect(told == 1)
    }

    @Test func toStationStillWaitingKeepsTheRigPickedForIt() async {
        let hub = TinyHub(), crew = crew(hub), picked = Statement.answer(.toStation, call: "1", getting: .init(place: "7", rig: "9"))
        crew.say(picked)
        await crew.answerFromAlert(.toStation, call: "1")
        #expect(hub.sent == [picked])
    }

    @Test func aFreshTapOnToStationStillWaitingIsANewTap() async throws {
        let hub = TinyHub(), store = Shelf(), crew = crew(hub, store), picked = Statement.answer(.toStation, call: "1", getting: .init(place: "7", rig: "9"))
        hub.set { $0.isDown = true }
        crew.say(picked)
        let old = try #require(store.state.withLock { $0.kept?.changes.first })
        try await Task.sleep(for: .milliseconds(5))
        await crew.answerFromAlert(.toStation, call: "1")
        let new = try #require(store.state.withLock { $0.kept?.changes.first })
        #expect(new.statement == picked && new.count > old.count && new.tap.clock > old.tap.clock)
    }

    @Test func toStationIsKeptAndTimeAskedForBeforeTheHubIsAsked() async {
        let hub = TinyHub(), store = Shelf(), told = Told()
        hub.set { $0.isHung = true }
        let crew = crew(hub, store, phone: told.phone), clock = HeldClock()
        crew.clock = clock
        let answering = Task { await crew.answerFromAlert(.toStation, call: "1") }
        #expect(await until { told.awake == 1 })
        #expect(store.state.withLock { $0.kept?.unsent(.call("1")) } == toStation && hub.sent.isEmpty)
        #expect(await until { hub.gate.waiting == 1 })
        clock.letGo()
        await answering.value
        // (not held by the request that doesn't give up: it is still there)
        #expect(hub.sent == [toStation] && hub.gate.waiting == 1)
        hub.gate.open()
    }

    /// Ended while the hub was being asked: what was kept is compared when it goes, and the rig stays.
    @Test func toStationKeptByAnAppThatWasEndedDoesNotDropTheRig() async throws {
        let hub = TinyHub(), store = Shelf(), picked = Statement.answer(.toStation, call: "1", getting: .init(place: "7", rig: "9"))
        let app = crew(hub), delivery = Task { await app.deliver() }
        app.say(picked)
        #expect(await until { hub.sent == [picked] })
        delivery.cancel()
        hub.set { $0.isHung = true }
        let ended = crew(hub, store), answering = Task { await ended.answerFromAlert(.toStation, call: "1") }
        #expect(await until { store.state.withLock { $0.kept?.unsent(.call("1")) } != nil })
        // (what the keychain holds as the app is ended; it is read back as written there)
        let left = Shelf(), kept = try JSONEncoder().encode(store.state.withLock { $0.kept })
        try left.write(JSONDecoder().decode(Outbox.self, from: kept))
        answering.cancel()
        hub.set { $0.isHung = false }
        let next = crew(hub, left), later = Task { await next.deliver() }
        #expect(await until { next.mine("1") == .toStation && next.unsent(.call("1")) == nil })
        #expect(hub.sent == [picked] && next.getting("1") != nil)
        later.cancel()
        hub.gate.open()
    }

    @Test func whatIsSaidByHandWinsOverATapNotYetCompared() async {
        let hub = TinyHub(), crew = crew(hub), clock = HeldClock()
        hub.set { $0.isHung = true }
        crew.clock = clock
        let answering = Task { await crew.answerFromAlert(.toStation, call: "1") }
        #expect(await until { hub.gate.waiting == 1 })
        crew.say(standDown)
        clock.letGo()
        await answering.value
        #expect(hub.sent == [standDown])
        hub.gate.open()
    }

    /// Kept before the keychain could be read, and merged when it can.
    @Test func aTapOnAnAlertDoesNotTakeThePlaceOfTheSameAnswerWaiting() {
        var kept = Outbox(), tapped = Outbox()
        let picked = Statement.answer(.toStation, call: "1", getting: .init(place: "7", rig: "9"))
        kept.say(picked)
        tapped.say(toStation, isUncompared: true)
        #expect(kept.adding(tapped).unsent(.call("1")) == picked)
        #expect(Outbox().adding(tapped).changes.first?.isUncompared == true)
    }

    @Test func aWordAboutASignInThatEndedStays() async {
        let hub = TinyHub(), told = Told(), crew = crew(hub, phone: told.phone)
        hub.set { $0.isSignedOut = true }
        await crew.answerFromAlert(.toScene, call: "1")
        crew.forget()
        #expect(told.said == ["lost"])
        #expect(Crew.Phone.goingAtSignOut(["dispatch:1", Crew.Phone.notice]) == ["dispatch:1"])
    }

    @Test func aLaterStartStillSignedOutLeavesTheWord() async {
        let hub = TinyHub(), store = Shelf(), told = Told()
        hub.set { $0.isSignedOut = true }
        let first = crew(hub, store, phone: told.phone)
        await first.answerFromAlert(.toScene, call: "1")
        first.forget()
        crew(hub, store, phone: told.phone).forget()
        #expect(told.said == ["lost"])
    }

    @Test func signedOutWithAnAnswerStillWaitingSaysItIsNotRecorded() async {
        let hub = TinyHub(), told = Told(), crew = crew(hub, phone: told.phone)
        hub.set { $0.isDown = true }
        await crew.answerFromAlert(.toScene, call: "1")
        crew.forget()
        #expect(told.said == ["waiting", "lost"])
    }

    @Test func aSendThatFailedIsSaidOnce() async {
        let hub = TinyHub(), told = Told(), crew = crew(hub, phone: told.phone)
        hub.set { $0.isDown = true }
        await crew.answerFromAlert(.toScene, call: "1")
        told.expire()
        #expect(told.said == ["waiting"])
    }

    @Test func aClosedCallIsSaidToBeClosed() async {
        let hub = TinyHub(), told = Told(), crew = crew(hub, phone: told.phone)
        hub.set { $0.isClosed = true }
        await crew.answerFromAlert(.toScene, call: "1")
        #expect(told.said == ["closed"])
    }

    @Test func anAnswerFromAnAlertGoesOnceWithTheAppRunningToo() async {
        let hub = TinyHub(), crew = crew(hub)
        hub.set { $0.isSlow = true }
        let delivery = Task { await crew.deliver() }
        await crew.answerFromAlert(.toScene, call: "1")
        #expect(hub.sent == [.answer(.toScene, call: "1")] && crew.allUnsent.isEmpty)
        try? await Task.sleep(for: .milliseconds(200))
        #expect(hub.sent.count == 1)
        delivery.cancel()
    }

    /// Said again it would replace the answer whole, and with it the rig picked in the app.
    @Test func toStationAlreadySaidIsNotSaidAgain() async {
        let hub = TinyHub()
        await crew(hub).answerFromAlert(.toStation, call: "1")
        await crew(hub).answerFromAlert(.toStation, call: "1")
        #expect(hub.sent == [toStation])
        await crew(hub).answerFromAlert(.notComing, call: "1")
        #expect(hub.sent == [toStation, standDown])
    }

    @Test func anAnswerGoesWhenWhatIsSaidCannotBeRead() async {
        let hub = TinyHub()
        hub.set { $0.isBehind = true }
        let crew = crew(hub)
        crew.patience = .milliseconds(1)
        await crew.answerFromAlert(.toStation, call: "1")
        #expect(hub.sent == [toStation])
    }

    // MARK: sending with the app woken for it

    /// Something said `ago` seconds ago and kept by an app that was ended before it could send it.
    private func kept(_ statement: Statement, ago: TimeInterval) -> Shelf {
        var outbox = Outbox()
        let now = Tap.now
        outbox.say(statement, at: .init(boot: now.boot, clock: now.clock - ago, wall: now.wall - ago))
        let store = Shelf()
        store.state.withLock { $0.kept = outbox }
        return store
    }

    @Test func thePhoneIsAskedOnceForEachThingSaid() async {
        let hub = TinyHub(), store = Shelf(), told = Told(), crew = crew(hub, store, phone: told.phone)
        hub.set { $0.isDown = true }
        #expect(await crew.tell(toStation) == .notSent)
        #expect(await crew.tell(.answer(.toStation, call: "1")) == .notSent)
        for _ in 0..<3 { _ = await crew.sendWaiting() }
        #expect(told.wakes == [true, true])                     // (two things said, five failed tries and more)
        // Not by the next run of the app either.
        let next = Told(), woken = wired(hub, store, next)
        #expect(await woken.sendWaiting() != nil)
        #expect(next.wakes == [])
        hub.set { $0.isDown = false }
        #expect(await woken.sendWaiting() == nil)
        #expect(next.wakes == [false] && next.said == [])
    }

    private func wired(_ hub: TinyHub, _ store: Shelf, _ told: Told) -> Crew {
        Crew(hub: hub, store: store, phone: told.phone, settling: .milliseconds(400), spacing: .milliseconds(20))
    }

    @Test func nothingIsAskedOfAPhoneThatIsSignedOut() async {
        let hub = TinyHub(), told = Told(), crew = wired(hub, Shelf(), told)
        hub.set { $0.isSignedOut = true }
        #expect(await crew.tell(toStation) == .notSent)
        #expect(told.wakes == [])
        hub.set { $0.isSignedOut = false; $0.isDown = true }
        _ = await crew.sendWaiting()
        crew.forget()
        #expect(told.wakes.last == false)
    }

    @Test func aLateAnswerGoesWithItsAgeAndNothingPopsUp() async {
        let hub = TinyHub(), told = Told(), crew = wired(hub, kept(toStation, ago: 3 * 3600), told)
        #expect(await crew.sendWaiting() == nil)
        #expect(hub.sent == [toStation] && abs(hub.age - 3 * 3600) < 60)
        #expect(crew.mine("1") == .toStation && told.said == [])
    }

    @Test func aLateAnswerToAClosedCallIsDroppedAndSaid() async {
        let hub = TinyHub(), told = Told(), crew = wired(hub, kept(toStation, ago: 3600), told)
        hub.set { $0.isClosed = true }
        #expect(await crew.sendWaiting() == nil)
        #expect(told.said == ["closed"] && crew.lost == [.call("1")])
    }

    @Test func lateDutyDoesNotOverwriteWhatWasSetSince() async {
        let hub = TinyHub(), told = Told(), crew = wired(hub, kept(.duty(isOn: true, until: nil), ago: 3600), told)
        hub.set { $0.isNewer = true }
        #expect(await crew.sendWaiting() == nil)
        #expect(hub.sent.count == 1 && abs(hub.age - 3600) < 60)
        #expect(told.said == [] && crew.lost.isEmpty)
    }

    @Test func whatWaitedOverADayIsNotSentByAWakeUp() async {
        let hub = TinyHub(), told = Told(), crew = wired(hub, kept(toStation, ago: 25 * 3600), told)
        #expect(await crew.sendWaiting() == nil)
        #expect(hub.sent == [] && told.said == ["lost"])
    }

    /// The transfer that wakes the app is asked for once: after it, only this brings the app back.
    @Test func aFailedTrySaysWhenToTryAgain() async {
        let hub = TinyHub()
        hub.set { $0.isDown = true }
        #expect(await wired(hub, kept(toStation, ago: 30), Told()).sendWaiting() == .seconds(300))
        let later = await wired(hub, kept(toStation, ago: 1200), Told()).sendWaiting()
        #expect(later.map { $0 >= .seconds(1200) && $0 < .seconds(1260) } == true)
        #expect(await wired(hub, kept(toStation, ago: 5 * 3600), Told()).sendWaiting() == .seconds(3600))
    }

    /// The lock screen's card shares the background refresh, and must not cancel it then.
    @Test func theRefreshIsWantedWhileSomethingWaits() async {
        let hub = TinyHub(), store = kept(toStation, ago: 30), crew = wired(hub, store, Told())
        #expect(crew.mayBeWaiting)                                // (also in a new run, before anything is sent)
        _ = await crew.sendWaiting()
        #expect(!crew.mayBeWaiting)
    }

    @Test func notSentYetStandsWhileWhatWasKeptCantBeRead() async {
        let hub = TinyHub(), store = kept(toStation, ago: 30), told = Told(), crew = wired(hub, store, told)
        store.state.withLock { $0.isLocked = true }
        told.said = ["waiting"]
        #expect(await crew.sendWaiting() == .seconds(300))
        #expect(told.said == ["waiting"] && crew.mayBeWaiting)
    }
}
