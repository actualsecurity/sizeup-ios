import Foundation
import SizeUpAPI
import Synchronization
import Testing
@testable import SizeUpKit

private func standing(_ change: (inout [String: Any]) -> Void = { _ in }) throws -> AlertStanding {
    var json = try fixture("PushState")
    change(&json)
    return AlertStanding(try JSONDecoder().decode(Components.Schemas.PushState.self, from: JSONSerialization.data(withJSONObject: json)))
}

private func body(_ name: String) throws -> Data { try JSONSerialization.data(withJSONObject: fixture(name)) }

private func sent(_ hub: FakeHub) async throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: await hub.sent) as? [String: Any])
}

private let phone = AlertPhone(token: Data(repeating: 0x0a, count: 32), isSandbox: true, permission: .authorized, critical: .notSupported)

@Test func thePhoneSaysWhatItMayDo() async throws {
    let fake = FakeHub(200, try body("PushState"))
    let standing = try await fake.client().register(phone)
    let asked = await fake.asked
    #expect(asked?.method == .put && asked?.path == "/api/v1/me/push")
    let said = try await sent(fake)
    #expect(said["token"] as? String == String(repeating: "0a", count: 32) && said["environment"] as? String == "sandbox")
    #expect(said["notifications"] as? String == "authorized" && said["critical"] as? String == "not_supported")
    #expect(standing.isRegistered && !standing.sendsCritical && !standing.mayHaveRadio)
    #expect(standing.choices[.dispatch] == .critical && standing.choices[.prealert] == .ordinary && standing.choices[.radio] == .off)
}

/// The hub may word a level or add a kind that this version doesn't know.
@Test func anUnknownLevelGoesBackAsItCame() async throws {
    let fake = FakeHub(200, try body("PushState"))
    var choices = try standing {
        var choices = $0["choices"] as! [String: Any]
        choices["aircraft"] = "vibrate"
        choices["weather"] = "ordinary"
        $0["choices"] = choices
    }.choices
    #expect(choices[.aircraft] == nil)
    choices[.dispatch] = .off
    _ = try await fake.client().choose(choices)
    let said = try await sent(fake)
    #expect(said["aircraft"] as? String == "vibrate" && said["dispatch"] as? String == "off" && said["emergency"] as? String == "critical")
}

@Test func aHubWithoutAlertsSaysSo() async {
    await #expect(throws: HubFailure.notServed) { try await FakeHub(404, Data(#"{"error": {"code": "not_found", "message": "x"}}"#.utf8)).client().register(phone) }
    await #expect(throws: HubFailure.busy) { try await FakeHub(502, Data("<html>".utf8)).client().register(phone) }
}

private final class AlertDesk: AlertHub {
    struct State { var phones: [AlertPhone] = []; var chosen: AlertChoices?; var failure: HubFailure?; var isSlow = false; var tests: [String] = []; var allowed = Int.max }
    private let state = Mutex(State())
    func set(_ change: @Sendable (inout State) -> Void) { state.withLock { change(&$0) } }
    var phones: [AlertPhone] { state.withLock { $0.phones } }
    var tests: [String] { state.withLock { $0.tests } }

    private func now() throws(HubFailure) -> AlertStanding {
        let chosen = state.withLock { $0.chosen }
        do { return try standing { if let chosen { $0["choices"] = ["dispatch", "prealert", "emergency", "aircraft", "radio"].reduce(into: [:]) { $0[$1] = chosen[.init(rawValue: $1)!]!.rawValue } } } } catch { throw .unexpected }
    }

    func register(_ phone: AlertPhone) async throws(HubFailure) -> AlertStanding {
        let (failure, isSlow, place) = state.withLock { $0.phones.append(phone); return ($0.failure, $0.isSlow, $0.phones.count) }
        // (held until the test lets more through: how many have failed doesn't then depend on how fast the machine is)
        while state.withLock({ place > $0.allowed }), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(2)) }
        if let failure { throw failure }
        let answer = try now()
        if isSlow { try? await Task.sleep(for: .milliseconds(150)) }
        return answer
    }

    func alertStanding() async throws(HubFailure) -> AlertStanding {
        if let failure = state.withLock({ $0.failure }) { throw failure }
        return try now()
    }

    func isAdmin() async throws(HubFailure) -> Bool { true }

    func choose(_ choices: AlertChoices) async throws(HubFailure) -> AlertStanding {
        if let failure = state.withLock({ $0.failure }) { throw failure }
        state.withLock { $0.chosen = choices }
        return try now()
    }

    func testAlert(_ level: AlertChoices.Level, key: String) async throws(HubFailure) -> AlertTest {
        state.withLock { $0.tests.append(key); return $0.tests.count } == 1 ? .onItsWay : .handedOver
    }
}

@MainActor private func until(_ what: () -> Bool) async -> Bool {
    for _ in 0..<300 { if what() { return true }; try? await Task.sleep(for: .milliseconds(10)) }
    return false
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct AlertLineTests {
    @Test func theHubHearsOfThePhoneAtTheStartAndOfEveryChange() async {
        let desk = AlertDesk(), line = AlertLine(hub: desk), keeping = Task { await line.keep() }
        line.set(phone)
        #expect(await until { line.standing?.isRegistered == true })
        line.set(phone)                                          // nothing new
        try? await Task.sleep(for: .milliseconds(50))
        #expect(desk.phones == [phone])
        var silenced = phone
        silenced.permission = .denied
        line.set(silenced)
        #expect(await until { desk.phones == [phone, silenced] })
        keeping.cancel()
    }

    @Test func aHubThatIsAwayIsAskedAgain() async {
        let desk = AlertDesk(), line = AlertLine(hub: desk, patience: .milliseconds(20)), keeping = Task { await line.keep() }
        desk.set { $0.failure = .unreachable }
        line.set(phone)
        #expect(await until { desk.phones.count >= 3 })
        #expect(line.failure == .unreachable && !line.isBroken)
        desk.set { $0.failure = nil }
        #expect(await until { line.standing != nil && line.failure == nil })
        let before = desk.phones.count
        desk.set { $0.failure = .unexpected; $0.allowed = before + 2 }
        var other = phone
        other.critical = .authorized
        line.set(other)
        // (the third is held: two have failed)
        #expect(await until { desk.phones.count == before + 3 })
        #expect(line.failure == .unexpected && !line.isBroken)
        desk.set { $0.allowed = .max }
        #expect(await until { line.isBroken })
        keeping.cancel()
    }

    @Test func aChoiceIsNeverUndoneByAnOlderAnswer() async throws {
        let desk = AlertDesk(), line = AlertLine(hub: desk), keeping = Task { await line.keep() }
        line.set(phone)
        #expect(await until { line.standing != nil })
        desk.set { $0.isSlow = true }
        var other = phone
        other.critical = .authorized
        line.set(other)
        #expect(await until { desk.phones.count == 2 })
        try await line.choose(.off, for: .dispatch)
        try await Task.sleep(for: .milliseconds(300))
        #expect(line.standing?.choices[.dispatch] == .off)
        keeping.cancel()
    }

    @Test func aChoiceTheHubDidNotTakeDoesNotShow() async throws {
        let desk = AlertDesk(), line = AlertLine(hub: desk), keeping = Task { await line.keep() }
        line.set(phone)
        #expect(await until { line.standing != nil })
        try await line.choose(.critical, for: .aircraft)         // no louder than it can be
        #expect(line.standing?.choices[.aircraft] == .ordinary)
        desk.set { $0.failure = .busy }
        await #expect(throws: HubFailure.busy) { try await line.choose(.off, for: .emergency) }
        #expect(line.standing?.choices[.emergency] == .critical)
        keeping.cancel()
    }

    /// Every start says "busy", as when Apple's side refuses the address: not a fault that mends itself unseen.
    @Test func aPhoneTheHubKeepsNotTakingIsStuck() async {
        let desk = AlertDesk(), line = AlertLine(hub: desk, patience: .milliseconds(1)), keeping = Task { await line.keep() }
        desk.set { $0.failure = .busy; $0.allowed = 5 }
        line.set(phone)
        // (the sixth is held: five have failed)
        #expect(await until { desk.phones.count == 6 })
        #expect(line.failure == .busy && !line.isStuck && !line.isRegistered)
        desk.set { $0.allowed = .max }
        #expect(await until { line.isStuck })
        desk.set { $0.failure = nil }
        #expect(await until { line.isRegistered })
        #expect(!line.isStuck)
        // A new address is not known until the hub has it.
        desk.set { $0.failure = .busy }
        line.set(AlertPhone(token: Data([1]), isSandbox: true, permission: .authorized, critical: .notSupported))
        #expect(!line.isRegistered && line.standing != nil)
        keeping.cancel()
    }

    @Test func comingBackToTheAppAsksAgain() async {
        let desk = AlertDesk(), line = AlertLine(hub: desk), keeping = Task { await line.keep() }
        line.set(phone)
        #expect(await until { line.isRegistered })
        line.look()
        #expect(await until { desk.phones == [phone, phone] })
        keeping.cancel()
    }

    @Test func anAnswerFromBeforeTheSignOutIsNotKept() async {
        let desk = AlertDesk(), line = AlertLine(hub: desk), keeping = Task { await line.keep() }
        desk.set { $0.isSlow = true }
        line.set(phone)
        #expect(await until { desk.phones.count == 1 })
        line.forget()
        try? await Task.sleep(for: .milliseconds(300))
        #expect(line.standing == nil && !line.isRegistered)
        keeping.cancel()
    }

    @Test func aTestIsSentOnceAndFollowed() async throws {
        let desk = AlertDesk()
        #expect(try await AlertLine(hub: desk).test(.critical) == .handedOver)
        #expect(desk.tests.count == 2 && Set(desk.tests).count == 1)
    }

    @Test func aPhoneWithoutAnAddressIsBrokenOnlyIfTheHubSendsAlerts() async {
        let desk = AlertDesk(), line = AlertLine(hub: desk), keeping = Task { await line.keep() }
        desk.set { $0.failure = .notServed }
        line.noAddress()
        #expect(await until { line.isNotServed })
        #expect(!line.isBroken)
        desk.set { $0.failure = nil }
        line.set(phone)
        #expect(await until { line.standing != nil })
        #expect(!line.isBroken)
        line.forget()
        #expect(line.standing == nil && !line.isBroken)
        line.noAddress()
        #expect(await until { line.isBroken })
        keeping.cancel()
    }

    @Test func whatIsSaidOfTheAlertsTellsChosenFromBroken() async throws {
        let line = AlertLine(hub: nil)
        #expect(line.summary(phoneAllows: nil) == .on)
        #expect(line.summary(phoneAllows: true) == .on)
        #expect(line.summary(phoneAllows: false) == .off)
    }
}
