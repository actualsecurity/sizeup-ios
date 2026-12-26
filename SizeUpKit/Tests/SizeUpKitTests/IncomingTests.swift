import Foundation
import HTTPTypes
import OpenAPIRuntime
import Synchronization
import Testing
@testable import SizeUpKit

private func page(_ status: String = "open", key: String? = "mine", phone: Bool = false, button: String? = "Casey Example",
                  delivery: String = "handed_off", canceledAt: Double? = nil, id: String = "318",
                  details: [String: Any]? = nil) throws -> [String: Any] {
    var sources: [[String: Any]] = []
    if phone { sources.append(["kind": "phone", "at": 1000, "by": NSNull(), "cancelled_at": NSNull()]) }
    if let button {
        sources.append(["kind": "button", "at": 1010, "by": ["id": "12", "name": button, "callsign": ""], "cancelled_at": canceledAt ?? NSNull() as Any])
    }
    var page = try #require(try fixture("IncomingPageResult")["page"] as? [String: Any])
    page.merge(["id": id, "status": status, "my_key": key ?? NSNull() as Any, "sources": sources, "delivery": ["state": delivery, "phones": 24],
                "incident_id": status == "matched" ? "1042" : NSNull() as Any, "details": details ?? NSNull() as Any]) { $1 }
    return page
}

private func raise(_ result: String, _ page: [String: Any]?, retry: Int? = nil) throws -> Data {
    try JSONSerialization.data(withJSONObject: ["result": result, "page": page ?? NSNull() as Any, "retry_after_s": retry ?? NSNull() as Any,
                                                "accepted_at": ["raised", "joined"].contains(result) ? 1020 : NSNull() as Any, "server_time": 1020])
}

private func stand(_ result: String, _ page: [String: Any]?) throws -> Data {
    try JSONSerialization.data(withJSONObject: ["result": result, "page": page ?? NSNull() as Any, "server_time": 1020])
}

/// From before details: refuses a press that has them.
private actor OldHub: ClientTransport {
    let raised: Data
    private(set) var sent: [String] = []
    init(raised: Data) { self.raised = raised }

    func send(_: HTTPRequest, body said: HTTPBody?, baseURL _: URL, operationID _: String) async throws -> (HTTPResponse, HTTPBody?) {
        let body = if let said { try await String(collecting: said, upTo: 65536) } else { "" }
        sent.append(body)
        let isRefused = body.contains("note") || body.contains("type")
        let refusal = Data(#"{"error":{"code":"bad_request","message":"x"}}"#.utf8)
        return (HTTPResponse(status: isRefused ? .badRequest : .ok, headerFields: [.contentType: "application/json"]), HTTPBody(isRefused ? refusal : raised))
    }
}

/// Answers as a test says, and keeps what it was sent.
private final class TinyHub: IncomingHub {
    struct State {
        /// What the next presses and cancels get; with none, no answer.
        var press: (status: Int, body: Data)?
        var cancel: Data?
        var cancelStatus = 200
        var items: [Data] = []
        var canSend = true, wait = 0.0, isServed = true
        /// The list is behind: it doesn't yet have what was just answered.
        var isBehind = false
        var presses: [(key: String, age: TimeInterval, another: Bool)] = []
        var cancels: [String] = []
        /// The types it takes; nil: a hub from before details.
        var types: [String]?
        var details: Data?
        var pressed: [CallDetails?] = [], described: [CallDetails] = []
    }
    private let state = Mutex(State())
    func set(_ change: @Sendable (inout State) -> Void) { state.withLock { change(&$0) } }
    var presses: [(key: String, age: TimeInterval, another: Bool)] { state.withLock { $0.presses } }
    var pressed: [CallDetails?] { state.withLock { $0.pressed } }
    var described: [CallDetails] { state.withLock { $0.described } }
    var cancels: [String] { state.withLock { $0.cancels } }

    func incoming() async throws(HubFailure) -> IncomingList {
        let (isServed, items, canSend, wait, types) = state.withLock { ($0.isServed, $0.items, $0.canSend, $0.wait, $0.types) }
        guard isServed else { throw .notServed }
        do {
            var json: [String: Any] = ["items": try items.map { try JSONSerialization.jsonObject(with: $0) }, "can_raise": canSend,
                                       "cooldown_until": wait > 0 ? 1000 + wait : NSNull() as Any, "server_time": 1000, "rev": "0a1b2c3d4e5f6a7b"]
            if let types { json["types"] = types.map { ["code": $0, "name": "\($0) by name"] } }
            return try await FakeHub(200, JSONSerialization.data(withJSONObject: json)).client().incoming()
        } catch let error as HubFailure { throw error } catch { throw .unexpected }
    }

    func press(key: String, age: TimeInterval, isAnotherCall: Bool, details: CallDetails?) async throws(HubFailure) -> PressAnswer {
        let answer = state.withLock { state in
            state.presses.append((key, age, isAnotherCall))
            state.pressed.append(details)
            return state.press
        }
        guard let answer else { throw .unreachable }
        keep(answer.body)
        return try await FakeHub(answer.status, answer.body).client().press(key: key, age: age, isAnotherCall: isAnotherCall, details: details)
    }

    func describePress(key: String, details: CallDetails) async throws(HubFailure) -> DetailsAnswer {
        let answer = state.withLock { state in
            state.described.append(details)
            return state.details
        }
        guard let answer else { throw .unreachable }
        keep(answer)
        return try await FakeHub(200, answer).client().describePress(key: key, details: details)
    }

    func cancelPress(key: String) async throws(HubFailure) -> CancelAnswer {
        let answer = state.withLock { state in
            state.cancels.append(key)
            return state.cancel
        }
        guard let answer else { throw .unreachable }
        keep(answer)
        return try await FakeHub(state.withLock { $0.cancelStatus }, answer).client().cancelPress(key: key)
    }

    /// As the hub does, it lists from then on what it answered about.
    private func keep(_ body: Data) {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any], let page = json["page"] as? [String: Any],
              let data = try? JSONSerialization.data(withJSONObject: page) else { return }
        set { if !$0.isBehind { $0.items = [data] } }
    }

    func answers(_ status: Int = 200, _ body: Data) { set { $0.press = (status, body) } }
    func lists(_ pages: [String: Any]...) throws {
        let data = try pages.map { try JSONSerialization.data(withJSONObject: $0) }
        set { $0.items = data }
    }
}

private final class Drawer: PressStore {
    let kept = Mutex<PendingPress?>(nil)
    func read() throws -> PendingPress? { kept.withLock { $0 } }
    func write(_ press: PendingPress?) throws { kept.withLock { $0 = press } }
}

@MainActor private final class Said {
    var told = 0, uncanceled = 0, takenBack = 0
    private var over: (@MainActor () -> Void)?
    var isAwake: Bool { over != nil }
    var phone: IncomingButton.Phone {
        IncomingButton.Phone(stayAwake: { self.over = $0 }, rest: { self.over = nil }, tellUnsent: { self.told += 1 },
                             tellUncanceled: { self.uncanceled += 1 }, takeBack: { self.takenBack += 1 })
    }
    func timeIsUp() { over?() }
}

/// So long that no machine is slow enough to run out of it: a test that wants it run out presses that long ago.
private let patience: TimeInterval = 1000

@MainActor private func button(_ hub: TinyHub, _ store: Drawer = Drawer(), phone: IncomingButton.Phone? = nil) -> IncomingButton {
    IncomingButton(hub: hub, store: store, phone: phone, patience: patience, tooOld: patience + 1, retry: 0.05)
}

private func ago(_ seconds: TimeInterval) -> Tap {
    let now = Tap.now
    return Tap(boot: now.boot, clock: now.clock - seconds, wall: now.wall - seconds)
}

@MainActor private func until(_ what: () -> Bool) async -> Bool {
    for _ in 0..<300 {
        if what() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return false
}

@MainActor private func running(_ button: IncomingButton, _ test: () async throws -> Void) async rethrows {
    let task = Task { await button.deliver() }
    defer { task.cancel() }
    try await test()
}

@MainActor struct IncomingTests {
    @Test func aNoticeThatItWasNotSentIsTakenBackOnceTheHubSaysItWas() async throws {
        let hub = TinyHub(), said = Said(), button = button(hub, phone: said.phone)
        try hub.answers(200, raise("raised", page(delivery: "none")))
        button.press(isAnotherCall: false)
        await running(button) { #expect(await until { said.told == 1 }) }
        let before = said.takenBack
        await button.read()                                   // still not sent: the notice stands
        #expect(said.takenBack == before)
        try hub.lists(page())
        await button.read()
        #expect(said.takenBack == before + 1)
        await button.read()                                   // once
        #expect(said.takenBack == before + 1 && said.told == 1)
    }

    @Test func onlyWhoMaySendSeesAButtonAndOnlyWhereItIsOffered() async throws {
        let hub = TinyHub(), button = button(hub)
        #expect(!button.canSend && button.word == nil)
        await button.read()
        #expect(button.canSend && button.word == nil)
        hub.set { $0.canSend = false }
        await button.read()
        #expect(!button.canSend)
        hub.set { $0.isServed = false }
        await button.read()
        #expect(button.list == nil)
    }

    @Test func whatTheBarShowsIsNotShownAgainToItsSender() async throws {
        let hub = TinyHub(), button = button(hub)
        // Another's page, and a ring: nothing of theirs in the bar.
        try hub.lists(page(key: nil, id: "1"), page(key: nil, phone: true, button: nil, id: "2"))
        await button.read()
        #expect(button.shownInBar.isEmpty)
        try hub.lists(page(phone: true))
        await button.read()
        #expect(button.shownInBar == ["318"])
        // Theirs withdrawn, the station phone rang too: the warning is shown again, as the ring's.
        try hub.lists(page(phone: true, canceledAt: 1015))
        await button.read()
        #expect(button.shownInBar.isEmpty)
    }

    @Test func aPressIsSentOnlyOnceTheHubHasIt() async throws {
        let hub = TinyHub(), store = Drawer(), button = button(hub, store)
        try hub.answers(200, raise("raised", page()))
        try hub.lists(page())
        button.press(isAnotherCall: false)
        #expect(button.word == .sending && button.canCancel)
        // (a second tap while the first is on its way)
        button.press(isAnotherCall: false)
        await running(button) { #expect(await until { if case .sent = button.word { true } else { false } }) }
        #expect(hub.presses.count == 1 && hub.presses[0].key.wholeMatch(of: /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/) != nil)
        #expect(try store.read() == nil)
        guard case .sent(let sent) = button.word else { return }
        #expect(sent.phones == .sent(24) && button.canCancel)
    }

    @Test func whatTheHubSaysOfAPressIsWhatIsShown() async throws {
        let cases: [(Int, Data, (IncomingButton.Word?) -> Bool)] = [
            (200, try raise("joined", page(phone: true, delivery: "queued")), { if case .sent(let page) = $0 { page.phones == .sending(24) && page.phoneRang } else { false } }),
            (200, try raise("raised", page(delivery: "failed")), { if case .sent(let page) = $0 { page.phones == .notSent } else { false } }),
            (200, try raise("joined", page("matched")), { if case .callIsIn(let page) = $0 { page.callID == "1042" } else { false } }),
            (200, try raise("already_raised", page(key: nil)), { if case .alreadySent(let page) = $0 { page.by == "Casey Example" } else { false } }),
            (200, try raise("cooling_down", nil, retry: 20), { $0 == .notSent(.justCanceled) }),
            (200, try raise("cooling_down", nil, retry: 0), { $0 == .notSent(.justCanceled) }),
            (200, try raise("something_new", nil), { $0 == .notSent(.unavailable) }),
            (409, Data(#"{"error":{"code":"too_old","message":"x"}}"#.utf8), { $0 == .notSent(.tooLate) }),
            (403, Data(#"{"error":{"code":"forbidden","message":"x"}}"#.utf8), { $0 == .notSent(.notAllowed) }),
            (404, Data(#"{"error":{"code":"not_found","message":"x"}}"#.utf8), { $0 == .notSent(.unavailable) }),
        ]
        for (status, body, isRight) in cases {
            let hub = TinyHub(), button = button(hub)
            hub.answers(status, body)
            button.press(isAnotherCall: false)
            await running(button) { #expect(await until { isRight(button.word) }, "\(status) \(String(decoding: body, as: UTF8.self)) \(String(describing: button.word))") }
            // Put away; a warning of their own that is still open stays.
            button.seen()
            #expect(button.word == button.mine.map { .sent($0) })
        }
    }

    @Test func aLostConnectionSendsTheSameKeyAndSaysWhenThereIsNoAnswer() async throws {
        var hub = TinyHub(), button = SizeUpKitTests.button(hub)
        button.press(isAnotherCall: false)
        await running(button) {
            #expect(await until { hub.presses.count > 2 })
            #expect(Set(hub.presses.map(\.key)).count == 1 && button.word == .sending)
        }
        // The patience runs out while it is trying.
        hub = TinyHub()
        button = SizeUpKitTests.button(hub)
        button.press(isAnotherCall: false, at: ago(patience - 0.1))
        await running(button) { #expect(await until { button.word == .noAnswer }) }
        // Then it waits until the press is too old to raise anything, and asks what happened.
        hub = TinyHub()
        button = SizeUpKitTests.button(hub)
        hub.answers(409, Data(#"{"error":{"code":"too_old","message":"x"}}"#.utf8))
        button.press(isAnotherCall: false, at: ago(patience + 0.5))
        await running(button) { #expect(await until { button.word == .notSent(.tooLate) }) }
        #expect(hub.presses.count == 1 && hub.presses[0].age > patience + 1)
    }

    @Test func aPressNotAnsweredIsKeptWhenTheAppIsEnded() async throws {
        let hub = TinyHub(), store = Drawer()
        button(hub, store).press(isAnotherCall: true)
        let key = try #require(try store.read()).key
        try hub.answers(200, raise("raised", page()))
        let again = button(hub, store)
        await running(again) { #expect(await until { if case .sent = again.word { true } else { false } }) }
        #expect(hub.presses.map(\.key) == [key] && hub.presses[0].another)
    }

    @Test func anotherCallIsItsOwnPress() async throws {
        let hub = TinyHub(), button = button(hub)
        try hub.answers(200, raise("raised", page()))
        await running(button) {
            button.press(isAnotherCall: false)
            #expect(await until { hub.presses.count == 1 && button.word != .sending })
            button.press(isAnotherCall: true)
            #expect(await until { hub.presses.count == 2 && button.word != .sending })
        }
        #expect(hub.presses[0].key != hub.presses[1].key && !hub.presses[0].another && hub.presses[1].another)
    }

    @Test func oneTapCancelsAnOpenOneWhereverItWasPressed() async throws {
        let hub = TinyHub(), button = button(hub)
        try hub.lists(page())
        await button.read()
        #expect(button.canCancel)
        let gone = try stand("cancelled", page("cancelled", canceledAt: 1020))
        hub.set { $0.cancel = gone; $0.wait = 30 }
        try hub.lists(page("cancelled", canceledAt: 1020))
        button.cancel()
        #expect(button.word == .canceling && !button.canCancel)
        await running(button) { #expect(await until { button.word == .canceled && button.waitUntil != nil }) }
        #expect(hub.cancels == ["mine"] && button.waitUntil!.timeIntervalSinceNow > 25)
    }

    @Test func aCancelIsSentUntilTheHubHasIt() async throws {
        let hub = TinyHub(), button = button(hub)
        button.press(isAnotherCall: false)
        button.cancel()
        try await running(button) {
            #expect(await until { hub.cancels.count > 1 })
            #expect(button.word == .canceling && hub.presses.isEmpty)
            let never = try stand("not_raised", nil)
            hub.set { $0.cancel = never }
            #expect(await until { button.word == .canceled })
        }
        #expect(Set(hub.cancels).count == 1)
    }

    @Test func aCancelSaysWhatStoodInItsWay() async throws {
        let cases: [(Data, (IncomingButton.Word?) -> Bool)] = [
            (try stand("withdrawn", page(phone: true, canceledAt: 1020)), { $0 == .withdrawn }),
            (try stand("already_ended", page("matched")), { if case .callIsIn = $0 { true } else { false } }),
            (try stand("already_ended", page("dismissed")), { $0 == .dismissed }),
            (try stand("already_ended", page("expired")), { $0 == .noCall }),
        ]
        for (body, isRight) in cases {
            let hub = TinyHub(), button = button(hub)
            try hub.lists(page())
            await button.read()
            hub.set { $0.cancel = body }
            button.cancel()
            await running(button) { #expect(await until { isRight(button.word) }) }
        }
    }

    @Test func whatHappensToAWarningLaterIsShown() async throws {
        let hub = TinyHub(), button = button(hub)
        try hub.answers(200, raise("raised", page()))
        try hub.lists(page())
        button.press(isAnotherCall: false)
        await running(button) { #expect(await until { if case .sent = button.word { true } else { false } }) }
        try hub.lists(page("matched"))
        await button.read()
        guard case .callIsIn = button.word else { Issue.record("\(String(describing: button.word))"); return }
        #expect(!button.canCancel)
        try hub.lists(page("dismissed"))
        await button.read()
        #expect(button.word == .dismissed)
        // Gone from the list: nothing is claimed of it, and nothing to cancel.
        try hub.answers(200, raise("raised", page()))
        try hub.lists(page())
        button.press(isAnotherCall: false)
        await running(button) { #expect(await until { if case .sent = button.word { true } else { false } }) }
        try hub.lists()
        await button.read()
        #expect(button.word == nil && !button.canCancel)
    }

    @Test func someoneElsesAndThePhonesAreSeenBeforeAPress() async throws {
        let hub = TinyHub(), button = button(hub)
        try hub.lists(page(key: nil))
        await button.read()
        #expect(button.others?.by == "Casey Example" && button.word == nil && !button.isPhoneRinging)
        try hub.lists(page(key: nil, phone: true, button: nil))
        await button.read()
        #expect(button.others == nil && button.isPhoneRinging)
    }

    @Test func cancelAfterAnotherCallCancelsThatOneThoughTheListIsBehind() async throws {
        let hub = TinyHub(), button = button(hub)
        try hub.answers(200, raise("raised", page()))
        try await running(button) {
            button.press(isAnotherCall: false)
            #expect(await until { if case .sent = button.word { true } else { false } })
            hub.set { $0.isBehind = true }
            try hub.answers(200, raise("raised", page(key: "second", id: "319")))
            button.press(isAnotherCall: true)
            #expect(await until { hub.presses.count == 2 && !button.isUnanswered })
            await button.read()
            button.cancel()
            #expect(await until { !hub.cancels.isEmpty })
        }
        #expect(hub.cancels.first == "second")
    }

    @Test func aPressTheListShowsDidGetThere() async throws {
        let hub = TinyHub(), button = button(hub)
        button.press(isAnotherCall: false)
        try await running(button) {
            #expect(await until { !hub.presses.isEmpty })
            try hub.lists(page(key: hub.presses[0].key))
            await button.read()
            guard case .sent(let sent) = button.word else { Issue.record("\(String(describing: button.word))"); return }
            #expect(sent.phones == .sent(24) && !button.isUnanswered)
        }
    }

    @Test func aPressThatDidNotGoOutIsToldOffScreen() async throws {
        let said = Said()
        let tooLate = Data(#"{"error":{"code":"too_old","message":"x"}}"#.utf8)
        // No answer in time.
        var hub = TinyHub(), button = SizeUpKitTests.button(hub, phone: said.phone)
        button.press(isAnotherCall: false, at: ago(patience - 0.1))
        await running(button) { #expect(await until { said.told == 1 }) }
        // Turned down.
        hub = TinyHub()
        button = SizeUpKitTests.button(hub, phone: said.phone)
        hub.answers(409, tooLate)
        button.press(isAnotherCall: false)
        await running(button) { #expect(await until { said.told == 2 }) }
        // iOS takes the app's time back before there is an answer.
        button = SizeUpKitTests.button(TinyHub(), phone: said.phone)
        button.press(isAnotherCall: false)
        said.timeIsUp()
        #expect(said.told == 3)
        // Sent: nothing to tell.
        hub = TinyHub()
        button = SizeUpKitTests.button(hub, phone: said.phone)
        try hub.answers(200, raise("raised", page()))
        button.press(isAnotherCall: false)
        await running(button) { #expect(await until { !button.isUnanswered }) }
        said.timeIsUp()
        #expect(said.told == 3)
    }

    @Test func aCancelGetsTimeOffScreenAndSaysWhenItIsNotThrough() async throws {
        let said = Said(), hub = TinyHub(), button = SizeUpKitTests.button(hub, phone: said.phone)
        try hub.lists(page())
        await button.read()
        button.cancel()
        #expect(said.isAwake)
        said.timeIsUp()
        #expect(said.uncanceled == 1 && said.told == 0 && !said.isAwake)
        // Answered later: the word is taken back.
        let gone = try stand("cancelled", page("cancelled", canceledAt: 1020)), before = said.takenBack
        hub.set { $0.cancel = gone }
        await running(button) { #expect(await until { button.word == .canceled }) }
        #expect(said.takenBack > before && said.uncanceled == 1 && !said.isAwake)
    }

    @Test func aCancelKeptFromBeforeGetsTimeToo() async throws {
        let said = Said(), hub = TinyHub(), store = Drawer()
        let first = SizeUpKitTests.button(hub, store)
        first.press(isAnotherCall: false)
        first.cancel()
        let again = SizeUpKitTests.button(hub, store, phone: said.phone)
        await running(again) {
            #expect(await until { said.isAwake })
            said.timeIsUp()
            #expect(said.uncanceled == 1 && said.told == 0)
        }
    }

    @Test func aCancelTheHubDoesNotTakeSaysSo() async throws {
        let hub = TinyHub(), button = button(hub)
        try hub.lists(page())
        await button.read()
        hub.set { $0.cancelStatus = 404; $0.cancel = Data(#"{"error":{"code":"not_found","message":"x"}}"#.utf8) }
        button.cancel()
        await running(button) { #expect(await until { button.word == .notCanceled }) }
    }

    @Test func detailsGoWithThePressOnlyToAHubThatTakesThem() async throws {
        for types in [nil, ["ALARM", "STRU"]] as [[String]?] {
            let hub = TinyHub(), button = button(hub)
            hub.set { $0.types = types }
            await button.read()
            #expect(button.types.map(\.code) == types ?? [])
            button.press(isAnotherCall: false, details: CallDetails(type: "STRU", note: " Smoke \n showing "))
            await running(button) { #expect(await until { !hub.pressed.isEmpty }) }
            #expect(hub.pressed.first == .some(types == nil ? nil : CallDetails(type: "STRU", note: "Smoke showing")))
        }
    }

    @Test func aHubThatTakesNoDetailsStillGetsThePress() async throws {
        let old = OldHub(raised: try stand("raised", page()))
        let client = HubClient(hub: hub, credential: FixedToken("a-token"), transport: old)
        let said = try await client.press(key: "00000000-0000-4000-8000-000000000001", age: 1, isAnotherCall: false,
                                          details: CallDetails(type: "STRU", note: "Smoke"))
        #expect(said.page?.id == "318")
        let sent = await old.sent
        #expect(sent.count == 2 && sent[0].contains("Smoke") && !sent[1].contains("Smoke") && !sent[1].contains("STRU"))
    }

    @Test func detailsAreKeptWithAPressThatHasNoAnswerYet() async throws {
        let hub = TinyHub(), store = Drawer(), first = button(hub, store)
        hub.set { $0.types = ["STRU"] }
        await first.read()
        first.press(isAnotherCall: false, details: CallDetails(type: "STRU"))
        await running(button(hub, store)) { #expect(await until { !hub.pressed.isEmpty }) }
        #expect(hub.pressed.first == .some(CallDetails(type: "STRU")))
        // One kept by the version before has none.
        let press = try #require(try store.read())
        var old = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(press)) as? [String: Any])
        old["details"] = nil
        #expect(try JSONDecoder().decode(PendingPress.self, from: JSONSerialization.data(withJSONObject: old)).details == nil)
    }

    @Test func detailsAreAddedAfterwards() async throws {
        let hub = TinyHub(), button = button(hub)
        hub.set { $0.types = ["STRU"] }
        try hub.lists(page())
        await button.read()
        // No answer: said so, and nothing is claimed.
        #expect(await button.describe(CallDetails(type: "STRU")) == nil && button.saving == .failed)
        let saved = try stand("saved", page(details: ["type": "STRU", "type_name": "Structure fire", "note": "Smoke"]))
        hub.set { $0.details = saved }
        #expect(await button.describe(CallDetails(type: "STRU", note: "Smoke ")) == CallDetails(type: "STRU", note: "Smoke"))
        #expect(button.saving == .idle && button.mine?.typeName == "Structure fire" && hub.described.last?.note == "Smoke")
        // The call came in first.
        let over = try stand("already_ended", page("matched"))
        hub.set { $0.details = over }
        #expect(await button.describe(CallDetails()) == nil && button.saving == .idle)
        // Nothing of theirs is open now.
        #expect(await button.describe(CallDetails(type: "STRU")) == nil && hub.described.count == 3)
    }

    @Test func aLongNoteIsCutAsTheHubCutsIt() {
        #expect(CallDetails(note: String(repeating: "x", count: 300)).tidy.note.count == CallDetails.longestNote)
        #expect(CallDetails(note: " \n ").tidy.isEmpty)
    }

    @Test func anAlertKnowsItsWarning() throws {
        func alert(_ id: String, _ kind: String) -> PushAlert? { PushAlert(title: "", body: "", userInfo: ["sizeup": ["id": id, "kind": kind, "at": 1000.0]]) }
        #expect(try #require(alert("prealert:318", "prealert")).incomingPage == "318")
        #expect(try #require(alert("dispatch:318", "dispatch")).incomingPage == nil)
    }

    @Test func signingOutForgetsThePress() throws {
        let hub = TinyHub(), store = Drawer(), button = button(hub, store)
        button.press(isAnotherCall: false)
        button.forget()
        #expect(try store.read() == nil && button.word == nil && button.list == nil)
    }
}
