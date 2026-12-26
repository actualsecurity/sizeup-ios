import Foundation
import Testing
@testable import SizeUpKit

private let house = Presence.Region(id: "example-1", kind: .firehouse, latitude: 10, longitude: 20, radius: 200)

/// A hub that keeps what it was told.
private actor Hub: AreaHub {
    var state = AreaState(sharing: "off", isThisPhone: false, regions: [house], lastSeq: nil)
    var shared: [(on: Bool, seq: Int)] = []
    var reports: [(at: String?, seq: Int)] = []
    var isReachable = true, isServed = true
    var answer: AreaAnswer?

    func set(_ change: @Sendable (isolated Hub) -> Void) { change(self) }

    func area() throws(HubFailure) -> AreaState {
        guard isServed else { throw .notServed }
        return state
    }

    func shareArea(_ on: Bool, seq: Int, age: TimeInterval) throws(HubFailure) -> AreaAnswer {
        shared.append((on, seq))
        guard isReachable else { throw .unreachable }
        (state.sharing, state.isThisPhone) = (on ? "on" : "off", on)
        return .taken(sharing: state.sharing, isThisPhone: on, lastSeq: nil)
    }

    func reportArea(_ report: Presence.Report, seq: Int) throws(HubFailure) -> AreaAnswer {
        reports.append((report.at, seq))
        guard isReachable else { throw .unreachable }
        return answer ?? .taken(sharing: "on", isThisPhone: true, lastSeq: seq)
    }
}

@MainActor private final class Watch: RegionWatching {
    var isWatching = false
    var found = Presence.Report(inside: true, at: "example-1", forSeconds: 0, ageSeconds: 0)
    func start(_ regions: [Presence.Region], home: String?) { isWatching = true }
    func resume() { isWatching = true }
    func check() {}
    func stop() { isWatching = false }
    func report() -> Presence.Report? { isWatching ? found : nil }
}

@MainActor private func session(_ hub: Hub, _ watch: Watch) async -> AreaSession {
    let session = AreaSession(hub: hub, watch: watch) { _ in }
    await session.refresh()
    return session
}

@Test @MainActor func nothingIsWatchedOrSentUntilThePersonSaysYes() async {
    let (hub, watch) = (Hub(), Watch())
    let session = await session(hub, watch)
    await session.send()
    await session.resume()
    #expect(session.isOffered && !session.isOn && !watch.isWatching)
    #expect(await hub.shared.isEmpty)
    #expect(await hub.reports.isEmpty)
    await session.turnOn()
    #expect(session.isOn && watch.isWatching)
    #expect(await hub.shared.map(\.on) == [true])
    #expect(await hub.reports.map(\.seq) == [2])
}

@Test @MainActor func aHubWithoutItOffersNothing() async {
    let (hub, watch) = (Hub(), Watch())
    await hub.set { $0.isServed = false }
    let session = await session(hub, watch)
    await session.turnOn()
    #expect(!session.isOffered && !session.isOn && !watch.isWatching)
    #expect(await hub.shared.isEmpty)
}

@Test @MainActor func aFindingIsSaidAgainWithItsCountAndANewOneWithTheNext() async {
    let (hub, watch) = (Hub(), Watch())
    let session = await session(hub, watch)
    await session.turnOn()
    await hub.set { $0.isReachable = false }
    watch.found = Presence.Report(inside: false, at: "", forSeconds: 5, ageSeconds: 5)
    await session.send()
    await session.send()
    watch.found = Presence.Report(inside: true, at: "example-1", forSeconds: 0, ageSeconds: 0)
    await session.send()
    #expect(await hub.reports.map(\.seq) == [2, 3, 3, 4])
}

@Test @MainActor func offStopsTheWatchingAtOnceAndIsSentUntilTheHubHasIt() async {
    let (hub, watch) = (Hub(), Watch())
    let session = await session(hub, watch)
    await session.turnOn()
    await hub.set { $0.isReachable = false }
    await session.turnOff()
    #expect(!session.isOn && !watch.isWatching && session.isOffUnsent)
    await hub.set { $0.isReachable = true }
    await session.refresh()
    #expect(!session.isOffUnsent)
    #expect(await hub.shared.map(\.seq) == [1, 3, 3])
    #expect(await hub.reports.count == 1)
}

@Test @MainActor func itStopsWhenAnotherPhoneTakesOverOrItIsTurnedOffElsewhere() async {
    for elsewhere in [true, false] {
        let (hub, watch) = (Hub(), Watch())
        let session = await session(hub, watch)
        await session.turnOn()
        if elsewhere {
            await hub.set { $0.answer = .stopped }
            await session.send()
        } else {
            await hub.set { $0.state.sharing = "off" }
            await session.refresh()
        }
        #expect(!session.isOn && !watch.isWatching && session.trouble == .stoppedElsewhere)
    }
}

@Test @MainActor func signedOutNothingGoesOn() async {
    let (hub, watch) = (Hub(), Watch())
    let session = await session(hub, watch)
    await session.turnOn()
    await session.forget()
    #expect(!session.isOn && !watch.isWatching && !session.isOffUnsent)
}

@Test func onlyTheAnswerIsSentNeverAPlace() async throws {
    let fake = FakeHub(200, try JSONSerialization.data(withJSONObject: fixture("AreaResult")))
    _ = try await fake.client().reportArea(Presence.Report(inside: true, at: "example-1", forSeconds: 12, ageSeconds: 1), seq: 7)
    let body = try #require(try JSONSerialization.jsonObject(with: await fake.sent) as? [String: Any])
    #expect(Set(body.keys) == ["inside", "at", "for_s", "seq", "age_s"])
}
