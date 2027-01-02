import Foundation
import SizeUpAPI
import Testing
import SizeUpLock
@testable import SizeUpKit

@MainActor
@Suite struct CardLineTests {
    actor Hub: CardHub {
        var features = CardFeatures(updates: true, starts: true)
        var said: [String] = []
        var refusals: [HubFailure] = []

        func set(_ features: CardFeatures) { self.features = features }
        func refuse(_ failures: [HubFailure]) { refusals = failures }
        private func take(_ words: String) throws(HubFailure) {
            if !refusals.isEmpty { throw refusals.removeFirst() }
            said.append(words)
        }
        func cardFeatures() async throws(HubFailure) -> CardFeatures { features }
        var counts: [Int] = []
        func keepCard(_ card: CardAddress, isSandbox: Bool, seq: Int) async throws(HubFailure) { counts.append(seq); try take("card \(card.token.first!) \(card.incident)") }
        func dropCard(activity: String, seq: Int) async throws(HubFailure) { counts.append(seq); try take("no card \(activity)") }
        func keepCardStart(_ token: Data, isSandbox: Bool, seq: Int) async throws(HubFailure) { counts.append(seq); try take("start \(token.first!)") }
        func dropCardStart(seq: Int) async throws(HubFailure) { counts.append(seq); try take("no start") }
    }

    private let first = CardAddress(token: Data([1]), activity: "a-card-of-example", incident: 7)
    private var second: CardAddress { CardAddress(token: Data([2]), activity: first.activity, incident: 7) }

    private func line(_ hub: Hub, again: Duration = .seconds(3600)) -> CardLine {
        CardLine(hub: hub, isSandbox: true, patience: .milliseconds(10), again: again)
    }

    private func settle(_ hub: Hub, _ words: [String]) async {
        for _ in 0..<300 where await hub.said != words { try? await Task.sleep(for: .milliseconds(10)) }
        // (and nothing more follows)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(await hub.said == words)
    }

    @Test func aNewTokenIsToldRightAway() async {
        let hub = Hub(), line = line(hub)
        let keeping = Task { await line.keep() }
        defer { keeping.cancel() }
        line.set(card: first)
        await settle(hub, ["card 1 7"])
        #expect(line.isFed)
        line.set(card: first)
        line.set(card: second)
        await settle(hub, ["card 1 7", "card 2 7"])
        line.set(card: nil)
        await settle(hub, ["card 1 7", "card 2 7", "no card a-card-of-example"])
        #expect(!line.isFed)
    }

    @Test func aRefusalIsTriedAgainWithTheNewest() async {
        let hub = Hub(), line = line(hub)
        await hub.refuse([.busy, .busy])
        line.set(card: first)
        line.set(card: second)
        let keeping = Task { await line.keep() }
        defer { keeping.cancel() }
        await settle(hub, ["card 2 7"])
    }

    @Test func aRetrySaysTheSameCountAndEachChangeAHigherOne() async {
        let hub = Hub(), line = line(hub)
        await hub.refuse([.busy])
        line.set(card: first)
        let keeping = Task { await line.keep() }
        defer { keeping.cancel() }
        await settle(hub, ["card 1 7"])
        line.set(card: second)
        await settle(hub, ["card 1 7", "card 2 7"])
        let counts = await hub.counts
        #expect(counts.count == 3 && counts[0] == counts[1] && counts[2] > counts[1])
    }

    @Test func aCardThatWentWhileTheAppWasNotRunningIsRemovedByName() async {
        let hub = Hub()
        var kept = CardMemory(features: CardFeatures(updates: true), seq: 9_000_000_000_000_000, activity: "one-from-before")
        let line = CardLine(hub: hub, isSandbox: true, memory: kept, remember: { kept = $0 }, patience: .milliseconds(10), again: .seconds(3600))
        let keeping = Task { await line.keep() }
        defer { keeping.cancel() }
        line.set(card: nil)
        await settle(hub, ["no card one-from-before"])
        // (the clock is behind the last count: one more all the same)
        #expect(await hub.counts == [9_000_000_000_000_001])
        #expect(kept.activity == nil)
    }

    @Test func nothingIsSaidWhileTheSwitchIsOff() async {
        let hub = Hub(), line = line(hub)
        await hub.set(CardFeatures())
        line.set(card: first)
        line.set(start: Data([9]))
        let keeping = Task { await line.keep() }
        defer { keeping.cancel() }
        await settle(hub, [])
        await hub.set(CardFeatures(updates: true))
        line.look()
        await settle(hub, ["card 1 7"])
        await hub.set(CardFeatures(updates: true, starts: true))
        line.look()
        await settle(hub, ["card 1 7", "start 9"])
    }

    @Test func nothingIsSaidOfACardNobodyHasLookedFor() async {
        let hub = Hub(), line = line(hub)
        let keeping = Task { await line.keep() }
        defer { keeping.cancel() }
        await settle(hub, [])
    }

    @Test func afterSignOutTheStartTokenIsToldAgainAndTheCardIsNot() async {
        let hub = Hub(), line = line(hub)
        let keeping = Task { await line.keep() }
        defer { keeping.cancel() }
        line.set(start: Data([9]))
        line.set(card: first)
        await settle(hub, ["card 1 7", "start 9"])
        line.forget()
        #expect(!line.isFed)
        line.look()
        await settle(hub, ["card 1 7", "start 9", "start 9"])
    }

    @Test func liveActivitiesSwitchedOffTakeTheStartTokenBack() async {
        let hub = Hub(), line = line(hub)
        let keeping = Task { await line.keep() }
        defer { keeping.cancel() }
        line.set(start: Data([9]))
        await settle(hub, ["start 9"])
        line.set(start: nil)
        await settle(hub, ["start 9", "no start"])
    }

    @Test func whatTheHubTookIsToldAgainAfterAWhile() async {
        let hub = Hub(), line = line(hub, again: .milliseconds(100))
        line.set(card: first)
        let keeping = Task { await line.keep() }
        defer { keeping.cancel() }
        for _ in 0..<300 where await hub.said.count < 2 { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(await Set(hub.said) == ["card 1 7"])
        #expect(await hub.said.count >= 2)
    }
}

/// The card as the hub pushes it: the examples the hub's own tests read (sizeup's LockScreenCard.json). ActivityKit
/// reads a push with a plain `JSONDecoder`.
@Suite struct CardStateTests {
    private struct Examples: Decodable {
        var attributes: [String: String]
        var states: [String: LockedCard]
    }

    private func examples() throws -> Examples {
        let file = try #require(Bundle.module.url(forResource: "LockScreenCard", withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder().decode(Examples.self, from: Data(contentsOf: file))
    }

    @Test func everyExampleIsRead() throws {
        let examples = try examples(), states = examples.states
        #expect(Set(states.keys) == ["one_call", "two_calls", "mayday", "closed", "test", "test_no_call"])
        #expect(examples.attributes == ["call": "412"])
        let one = try #require(states["one_call"]?.calls.first)
        #expect(one == LockedCall(id: "412", type: "Structure fire", address: "100 Example Ave", isEmergency: true, opened: 1_798_000_000,
                                  answer: "To station", coming: 4, isGoing: true, rigs: "E1 on scene · E2 responding"))
        // (seconds since 1970, plain numbers: not the decoder's dates, which count from 2001)
        #expect(states["one_call"]?.asOf == 1_798_000_060)
        #expect(states["two_calls"]?.calls.count == 2 && states["two_calls"]?.more == 1)
        #expect(states["two_calls"]?.calls.last?.coming == nil)
        #expect(states["mayday"]?.alarm == .init(words: "MAYDAY · FG1", isDrill: false))
        #expect(states["closed"]?.calls.isEmpty == true)
        #expect(states["test"]?.calls.first?.type == "TEST · Structure fire")
        #expect(states["test"]?.isTest == true && states["test"]?.isBareTest == false)
        #expect(states["test_no_call"]?.isBareTest == true)
    }

    @Test func aStateWithOnlyWhatIsNeededOrMoreThanIsKnownIsRead() throws {
        let least = #"{"asOf": 5, "calls": [{"id": "1", "type": "Alarm"}], "alarm": {"words": "MAYDAY"}}"#
        let more = #"{"asOf": 5, "new": 1, "calls": [{"id": "1", "type": "Alarm", "new": "x", "address": null, "isGoing": null}]}"#
        for words in [least, more] {
            let card = try JSONDecoder().decode(LockedCard.self, from: Data(words.utf8))
            #expect(card.calls == [LockedCall(id: "1", type: "Alarm", address: "", isEmergency: false, opened: 0)])
        }
    }
}

/// The hub's "TEST" push: seen long enough, never taken for a call or for what was read.
@Suite struct TestCardTests {
    private let call = LockedCall(id: "7", type: "Alarm", address: "100 Example Ave", isEmergency: false, opened: 1)
    private let line = LockedCall(id: "", type: "TEST", address: "", isEmergency: false, opened: 0, answer: "")
    private var real: LockedCard { LockedCard(calls: [call], asOf: 100) }
    private var test: LockedCard { LockedCard(calls: [line], asOf: 500) }

    @Test func itIsKnownByItsWordsAndIsGivenNoCallsName() {
        #expect(test.isBareTest && test.isTest && !real.isTest)
        #expect(test.naming("7").calls.first?.id == "")
        #expect(!LockedCard(calls: [call, line], asOf: 1).isBareTest)
    }

    @Test func itStandsWhileThePhoneIsLockedAndGivesWayToOpeningNewsOrAMinute() {
        func step(_ card: LockedCard, isLeaving: Bool = false, isOpening: Bool = false) -> LockedCard.Step {
            card.step(over: test, after: real, isOn: true, isWanted: false, isLeaving: isLeaving, isOpening: isOpening)
        }
        // (read before the test's time: still not older than what is up)
        #expect(step(real) == .keep)
        #expect(step(real, isLeaving: true) == .keep)
        #expect(step(real, isOpening: true) == .update)
        var news = real
        news.alarm = .init(words: "MAYDAY", isDrill: false)
        #expect(step(news) == .update)
        var later = real
        later.asOf = 561
        #expect(step(later) == .update)
        #expect(LockedCard(calls: [], asOf: 100).step(over: test, after: real, isOn: true, isWanted: false) == .takeDown)
    }

    /// The test over the real calls: "TEST · " in front of each type.
    private var over: LockedCard {
        var card = real
        card.calls[0].type = LockedCall.testPrefix + card.calls[0].type
        card.asOf = 500
        return card
    }

    @Test func aTestOverRealCallsGivesWayTheSameAndIsNotItselfNews() {
        func step(_ card: LockedCard, after last: LockedCard?, isOpening: Bool = false) -> LockedCard.Step {
            card.step(over: over, after: last, isOn: true, isWanted: false, isOpening: isOpening)
        }
        #expect(over.isTest && !over.isBareTest)
        #expect(over.calls[0].plainType == "Alarm" && over.calls[0].id == "7")
        #expect(step(real, after: real) == .keep)
        #expect(step(real, after: nil) == .keep)
        #expect(step(real, after: real, isOpening: true) == .update)
        var corrected = real
        corrected.calls[0].address = "200 Sample Street"
        #expect(step(corrected, after: real) == .update)
        #expect(step(corrected, after: nil) == .update)
    }

    @Test func aTypeCutToMakeRoomForTheWordIsNotNews() {
        var long = real
        long.calls[0].type = String(repeating: "x", count: 60)
        var shown = long
        shown.calls[0].type = String((LockedCall.testPrefix + long.calls[0].type).prefix(60))
        #expect(long.step(over: shown, after: nil, isOn: true, isWanted: false) == .keep)
    }
}

/// A push puts up a card that says nothing of what this phone said "Not coming" to.
@Suite struct DeclinedAfterAPushTests {
    private let now = 1000.0

    private func call(_ id: String, isEmergency: Bool = false) throws -> SizeUp {
        let json = try fixture("Incident").merging(["id": id, "emergency": isEmergency]) { $1 }
        return SizeUp(try JSONDecoder().decode(Components.Schemas.Incident.self, from: JSONSerialization.data(withJSONObject: json)), asOf: now)
    }

    private func next(_ open: [SizeUp], declined: [String: Bool]) -> LockedCard? {
        // (the push: newer than anything made here, and without `declined`)
        let basis = LockedCard.basis(up: LockedCard(calls: [], asOf: 900), last: nil, declined: declined)
        return LockedCard.of(open, asOf: Date(timeIntervalSince1970: now), answers: [:], alarms: [], previous: basis)
    }

    @Test func itDoesNotComeBack() throws {
        let card = try #require(next([try call("1"), try call("2")], declined: ["1": false]))
        #expect(card.calls.map(\.id) == ["2"])
        #expect(card.declined == ["1": false])
    }

    @Test func oneThatBecameAnEmergencySinceDoes() throws {
        let card = try #require(next([try call("1", isEmergency: true)], declined: ["1": false]))
        #expect(card.calls.map(\.id) == ["1"])
    }
}
