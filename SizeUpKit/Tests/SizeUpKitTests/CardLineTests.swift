import Foundation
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
        #expect(Set(states.keys) == ["one_call", "two_calls", "mayday", "closed", "test"])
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
        #expect(states["test"]?.calls.first?.type == "TEST")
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
