import Foundation
import Synchronization
import Testing
@testable import SizeUpKit

/// The hub as the actions meet it: what it reads, and what it is sent.
private final class FewHub: QuickHub, CrewHub {
    struct State {
        var calls: [String] = []
        /// Those whose time can't be read, and rows with no id.
        var untimed: Set<String> = []
        var nameless = 0
        var notices: Set<String> = []
        var isOn = false
        var until: Double = 0
        var readFailure: HubFailure?, sendFailure: HubFailure?
        var isClosed = false
        var sent: [Statement] = []
        var isSlow = false
        var isHung = false, isAutomatic = false
    }
    /// Where those wait who ask while it is hung.
    let gate = Gate()
    let state = Mutex(State())
    func set(_ change: @Sendable (inout State) -> Void) { state.withLock { change(&$0) } }
    var sent: [Statement] { state.withLock { $0.sent } }

    private func client(_ name: String, _ change: (inout [String: Any]) -> Void) throws -> HubClient {
        var json = try fixture(name)
        change(&json)
        return try FakeHub(200, JSONSerialization.data(withJSONObject: json)).client()
    }

    func board() async throws(HubFailure) -> HubClient.Board {
        await hang()
        let (failure, ids, notices) = state.withLock { ($0.readFailure, $0.calls, $0.notices) }
        let (untimed, nameless) = state.withLock { ($0.untimed, $0.nameless) }
        if let failure { throw failure }
        do {
            let call = try fixture("Incident")
            var rows = ids.map { id in
                var row = call.merging(["id": id, "notice": notices.contains(id), "emergency": false]) { $1 }
                if untimed.contains(id) { row["created_at"] = nil }
                return row
            }
            rows += (0..<nameless).map { _ in call.merging(["emergency": false, "source": "CAD feed", "created_at": 990.0]) { $1 }.filter { $0.key != "id" } }
            let list: [String: Any] = ["incidents": rows, "units": [Any](), "alarms": [Any](),
                                      "server_time": 1000.0, "epoch": NSNull(), "rev": "0a1b2c3d4e5f6a7b"]
            return try await FakeHub(200, JSONSerialization.data(withJSONObject: list)).client().board()
        } catch { throw .unexpected }
    }

    private var mine: [String: Any] {
        let (isOn, until, isAutomatic) = state.withLock { ($0.isOn, $0.until, $0.isAutomatic) }
        return ["auto": isAutomatic, "on": isOn, "since": isOn ? 1.0 : NSNull(), "until": isOn ? until : NSNull(), "updated_at": NSNull()]
    }

    /// A connection that neither answers nor gives up.
    private func hang() async { if state.withLock({ $0.isHung }) { await gate.pass() } }

    func roster() async throws(HubFailure) -> Roster {
        await hang()
        if let failure = state.withLock({ $0.readFailure }) { throw failure }
        do { return try await client("DutyRoster") { $0["mine"] = mine; $0["server_time"] = 1000.0 }.roster() }
        catch { throw .unexpected }
    }

    func coming(to _: String) async throws(HubFailure) -> Coming { throw .notServed }

    func person() async throws(HubFailure) -> String? { nil }

    func send(_ change: Outbox.Change) async throws(HubFailure) -> HubClient.Reply {
        if let failure = state.withLock({ $0.sendFailure }) { throw failure }
        if state.withLock({ $0.isSlow }) { try? await Task.sleep(for: .milliseconds(100)) }
        let isClosed = state.withLock { state in
            state.sent.append(change.statement)
            if case .duty(let isOn, _, _) = change.statement, !state.isClosed { (state.isOn, state.until) = (isOn, 90_000) }
            return state.isClosed
        }
        if isClosed { return .init(outcome: .refused, last: nil, standing: nil) }
        do { return try await client("DutyResult") { $0["current"] = mine; $0["result"] = "applied"; $0["last_seq"] = change.count }.send(change) }
        catch { throw .unexpected }
    }
}

private final class Kept: OutboxStore {
    private let kept: Mutex<Outbox>
    init(_ outbox: Outbox) { kept = Mutex(outbox) }
    func read() -> Outbox? { kept.withLock { $0 } }
    func write(_ outbox: Outbox) { kept.withLock { $0 = outbox } }
}

@MainActor private func made(_ hub: FewHub, signedIn: Bool? = true) -> (QuickActions, Crew) {
    let crew = Crew(hub: hub, store: nil, phone: .none, settling: .zero, spacing: .zero)
    return (QuickActions(hub: hub, crew: crew) { signedIn }, crew)
}

@MainActor private func until(_ what: () -> Bool) async -> Bool {
    for _ in 0..<1000 { if what() { return true }; try? await Task.sleep(for: .milliseconds(10)) }
    return false
}

private let goOn = Statement.duty(isOn: true, until: nil), goOff = Statement.duty(isOn: false, until: nil)

@MainActor @Suite(.timeLimit(.minutes(1))) struct QuickActionsTests {
    @Test func aNoticeIsNotTheNewestCall() async {
        let hub = FewHub(), (actions, _) = made(hub)
        hub.set { $0.calls = ["9", "3"]; $0.notices = ["9"] }
        guard case .newest(let call) = await actions.run(.newestCall) else { Issue.record("no call"); return }
        #expect(call.id == "3")
        hub.set { $0.notices = ["9", "3"] }
        #expect(await actions.run(.newestCall) == .noOpenCalls)
    }

    @Test func theNewestCallIsTheFirstOfTheList() async {
        let hub = FewHub(), (actions, _) = made(hub)
        #expect(await actions.run(.newestCall) == .noOpenCalls)
        hub.set { $0.calls = ["7", "3"] }
        guard case .newest(let call) = await actions.run(.newestCall) else { Issue.record("no call"); return }
        #expect(call.id == "7")
        hub.set { $0.readFailure = .unreachable }
        #expect(await actions.run(.newestCall) == .cannotRead(.unreachable))
    }

    @Test func signedOutNothingIsAskedOrSent() async {
        let hub = FewHub()
        for action in QuickAction.allCases {
            #expect(await made(hub, signedIn: false).0.run(action) == .signedOut)
            #expect(await made(hub, signedIn: nil).0.run(action) == .locked)
        }
        hub.set { $0.readFailure = .signInNeeded }
        for action in QuickAction.allCases { #expect(await made(hub).0.run(action) == .signedOut) }
        #expect(hub.sent.isEmpty)
    }

    @Test func dutyIsSetAndSaidAsTheHubHasIt() async {
        let hub = FewHub(), (actions, _) = made(hub)
        #expect(await actions.run(.onDuty) == .onDuty(until: Date(timeIntervalSince1970: 90_000), already: false))
        #expect(await actions.run(.offDuty) == .offDuty(already: false))
        #expect(hub.sent == [goOn, goOff])
    }

    /// Asking again must not move an end that was set.
    @Test func onByHandAlreadyIsLeftAlone() async {
        let hub = FewHub(), (actions, _) = made(hub)
        hub.set { ($0.isOn, $0.until) = (true, 5000) }
        #expect(await actions.run(.onDuty) == .onDuty(until: Date(timeIntervalSince1970: 5000), already: true))
        #expect(hub.sent.isEmpty)
    }

    /// Else arriving somewhere later could put them back on.
    @Test func offIsAlwaysSaid() async {
        let hub = FewHub(), (actions, _) = made(hub)
        #expect(await actions.run(.offDuty) == .offDuty(already: true))
        #expect(hub.sent == [goOff])
    }

    @Test func automaticDutyBecomesTheirsByAskingForIt() async {
        let hub = FewHub(), (actions, _) = made(hub)
        hub.set { ($0.isOn, $0.until, $0.isAutomatic) = (true, 5000, true) }
        #expect(await actions.run(.onDuty) == .onDuty(until: Date(timeIntervalSince1970: 90_000), already: false))
        #expect(hub.sent == [goOn])
    }

    // MARK: started cold, with something kept from before

    private func cold(_ waiting: Statement, ago: TimeInterval = 60, hubIsOn: Bool) -> (FewHub, QuickActions, Crew) {
        var outbox = Outbox()
        let now = Tap.now
        outbox.say(waiting, at: .init(boot: now.boot, clock: now.clock - ago, wall: now.wall - ago))
        let hub = FewHub(), store = Kept(outbox)
        hub.set { ($0.isOn, $0.until) = (hubIsOn, 5000) }
        let crew = Crew(hub: hub, store: store, phone: .none, settling: .zero, spacing: .zero)
        return (hub, QuickActions(hub: hub, crew: crew) { true }, crew)
    }

    @Test func onReplacesAnOffThatStillWaits() async {
        let (hub, actions, crew) = cold(goOff, hubIsOn: true)
        #expect(await actions.run(.onDuty) == .onDuty(until: Date(timeIntervalSince1970: 90_000), already: false))
        #expect(hub.sent == [goOn] && crew.unsent(.duty) == nil)
    }

    @Test func offReplacesAnOnThatStillWaits() async {
        let (hub, actions, crew) = cold(goOn, hubIsOn: false)
        #expect(await actions.run(.offDuty) == .offDuty(already: false))
        #expect(hub.sent == [goOff] && crew.unsent(.duty) == nil)
    }

    @Test func whatWaitedOverADayDoesNotGo() async {
        let (hub, actions, crew) = cold(goOff, ago: 25 * 3600, hubIsOn: true)
        #expect(await actions.run(.onDuty) == .onDuty(until: Date(timeIntervalSince1970: 5000), already: true))
        #expect(hub.sent.isEmpty && crew.unsent(.duty) == nil)
    }

    @Test func givenUpOnTheOldWordStillDoesNotGo() async {
        var (hub, actions, crew) = cold(goOff, hubIsOn: true)
        let clock = HeldClock()
        actions.clock = clock
        hub.set { $0.isHung = true }
        let asking = Task { [actions] in await actions.run(.onDuty) }
        #expect(await until { hub.gate.waiting == 1 })
        clock.letGo()
        #expect(await asking.value == .dutyNotSent(on: true, why: nil))
        #expect(crew.unsent(.duty) == goOn)
        // (and once the hub answers, only what was said last goes)
        hub.gate.open()
        #expect(await until { hub.sent == [goOn] })
    }

    @Test func whyItWasNotSentIsKeptApart() async {
        let hub = FewHub(), (actions, _) = made(hub)
        hub.set { $0.sendFailure = .busy }
        #expect(await actions.run(.onDuty) == .dutyNotSent(on: true, why: .busy))
        hub.set { $0.sendFailure = .signInNeeded }
        #expect(await actions.run(.offDuty) == .signedOut)
    }

    @Test func itGivesUpInItsOwnTime() async {
        let hub = FewHub()
        var (actions, crew) = made(hub)
        let clock = HeldClock()
        actions.clock = clock
        hub.set { $0.isHung = true }
        let asking = Task { [actions] in await actions.run(.onDuty) }
        #expect(await until { hub.gate.waiting == 1 })
        clock.letGo()
        #expect(await asking.value == .tooSlow)
        #expect(await actions.run(.newestCall) == .cannotRead(.unreachable))
        // (nor later, when the hub does answer)
        hub.gate.open()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(hub.sent.isEmpty && crew.unsent(.duty) == nil)
    }

    @Test func aHubWithoutDutyIsSaidAndSentNothing() async {
        let hub = FewHub(), (actions, crew) = made(hub)
        hub.set { $0.readFailure = .notServed }
        #expect(await actions.run(.onDuty) == .noDuty)
        #expect(await actions.run(.offDuty) == .noDuty)
        #expect(hub.sent.isEmpty && crew.unsent(.duty) == nil)
    }

    @Test func whatCantBeSentSaysSoAndWaits() async {
        let hub = FewHub(), (actions, crew) = made(hub)
        hub.set { ($0.readFailure, $0.sendFailure) = (.unreachable, .unreachable) }
        #expect(await actions.run(.onDuty) == .dutyNotSent(on: true, why: .unreachable))
        #expect(crew.unsent(.duty) == goOn)
        // Asked again with the connection back: the one already said goes, once.
        hub.set { ($0.readFailure, $0.sendFailure) = (nil, nil) }
        #expect(await actions.run(.onDuty) == .onDuty(until: Date(timeIntervalSince1970: 90_000), already: false))
        #expect(hub.sent == [goOn])
    }

    /// What waits here is newer than what the hub has: the opposite still has to be said.
    @Test func theOppositeOfWhatWaitsIsSent() async {
        let hub = FewHub(), (actions, crew) = made(hub)
        crew.say(goOn)
        #expect(await actions.run(.offDuty) == .offDuty(already: false))
        #expect(hub.sent == [goOff])
    }

    /// On screen, what delivers everything is at it too.
    @Test func itIsSentOnceWhileTheAppDeliversToo() async {
        let hub = FewHub(), (actions, crew) = made(hub)
        hub.set { $0.isSlow = true }
        let delivery = Task { await crew.deliver() }
        try? await Task.sleep(for: .milliseconds(20))
        #expect(await actions.run(.onDuty) == .onDuty(until: Date(timeIntervalSince1970: 90_000), already: false))
        #expect(hub.sent == [goOn])
        delivery.cancel()
    }

    /// Asked by a shortcut, nothing else of the app may be running: the phone is let rest once it is at the hub, and only then.
    @Test func thePhoneStaysAwakeOnlyForWhatHasntGone() async {
        let hub = FewHub()
        var rests = 0
        let crew = Crew(hub: hub, store: nil, phone: .init(stayAwake: { _ in }, rest: { rests += 1 }, tellUnsent: {}, takeBack: {}), settling: .zero, spacing: .zero)
        let actions = QuickActions(hub: hub, crew: crew) { true }
        hub.set { $0.sendFailure = .unreachable }
        #expect(await actions.run(.onDuty) == .dutyNotSent(on: true, why: .unreachable))
        #expect(rests == 0)
        hub.set { $0.sendFailure = nil }
        #expect(await actions.run(.onDuty) == .onDuty(until: Date(timeIntervalSince1970: 90_000), already: false))
        #expect(rests == 1)
    }

    @Test func whatTheHubWontTakeIsSaid() async {
        let hub = FewHub(), (actions, _) = made(hub)
        hub.set { $0.isClosed = true }
        #expect(await actions.run(.onDuty) == .dutyNotRecorded)
    }
}

@MainActor @Test func theNewestCallIsOneWhoseTimeIsKnown() async {
    let hub = FewHub()
    hub.set { ($0.calls, $0.untimed) = (["1", "2"], ["1"]) }
    let (actions, _) = made(hub)
    guard case .newest(let call) = await actions.run(.newestCall) else { Issue.record("no call"); return }
    #expect(call.id == "2")
    hub.set { $0.calls = ["1"] }
    guard case .newest(let only) = await actions.run(.newestCall) else { Issue.record("no call"); return }
    #expect(only.id == "1")
}

@MainActor @Test func nothingIsAskedOfACallWithNoId() async throws {
    let hub = FewHub()
    hub.set { $0.nameless = 1 }
    let (_, crew) = made(hub)
    let call = try #require(try await hub.board().calls.first)
    #expect(SizeUp.isNameless(call.id) && !crew.mayAnswer(call.id) && crew.asks(call.id, read: call, alertSaysNotice: true) == .nothing)
}
