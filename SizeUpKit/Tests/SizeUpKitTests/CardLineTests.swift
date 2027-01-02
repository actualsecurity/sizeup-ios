import Foundation
import Testing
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
        func keepCard(_ card: CardAddress, isSandbox: Bool) async throws(HubFailure) { try take("card \(card.token.first!) \(card.incident)") }
        func dropCard() async throws(HubFailure) { try take("no card") }
        func keepCardStart(_ token: Data, isSandbox: Bool) async throws(HubFailure) { try take("start \(token.first!)") }
        func dropCardStart() async throws(HubFailure) { try take("no start") }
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
        await settle(hub, ["card 1 7", "card 2 7", "no card"])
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
