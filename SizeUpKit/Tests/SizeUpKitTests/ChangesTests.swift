import Foundation
import Testing
@testable import SizeUpKit

@Test func theHubsEventsAreRead() {
    // (as the hub's contract shows them, without the empty lines, which `lines` leaves out)
    let said = """
        retry: 3000
        id: 9f3a1c6e2b4d-41
        event: hello
        data: {"epoch":"9f3a1c6e2b4d","head":41,"server_time":1767225600.5}
        id: 9f3a1c6e2b4d-42
        event: change
        data: {"seq":42,"epoch":"9f3a1c6e2b4d","kind":"alarm","id":"14","rev":"c1d2","at":1767225601.2,"server_time":1767225601.3}
        event: heartbeat
        data: {"server_time":1767225616.3}
        : a comment
        event: something new
        data: {}
        event: manning
        data: {}
        event: change
        data: not json
        event: close
        data: {"reason":"handover"}
        """
    var reader = NewsReader()
    #expect(said.split(separator: "\n").compactMap { reader.take($0) }
        == [.listening, .changed(kind: "alarm", id: "14"), .quiet, .manning, .closing(reason: "handover")])
}

@Test func aHubThatCannotBeReachedSaysSo() async {
    let client = HubClient(hub: URL(string: "http://127.0.0.1:9")!, credential: FixedToken("a"))
    await #expect(throws: HubFailure.unreachable) { for try await _ in client.news() {} }
}

@MainActor @Test(.timeLimit(.minutes(1))) func aRingWakesAndOneMissedIsAnsweredAtOnce() async {
    let bell = Bell(), heard = bell.rings
    let waiting = Task { await bell.wait(since: heard, upTo: .seconds(600)) }
    await Task.yield()
    bell.ring()
    #expect(await waiting.value == .news)
    #expect(await bell.wait(since: heard, upTo: .seconds(60)) == .news)          // it rang while the app was reading
    #expect(await bell.wait(since: bell.rings, upTo: .milliseconds(5)) == .nothing)
}

@MainActor @Test func whatCannotWaitIsNotHiddenByWhatCan() async {
    let bell = Bell(), heard = bell.rings
    bell.ring(isUrgent: true)
    bell.ring()
    #expect(await bell.wait(since: heard, upTo: .seconds(60)) == .urgent)
}

@MainActor @Test(.timeLimit(.minutes(1))) func leavingEndsTheWait() async {
    let bell = Bell()
    let waiting = Task { await bell.wait(since: bell.rings, upTo: .seconds(600)) }
    await Task.yield()
    waiting.cancel()
    #expect(await waiting.value == .nothing)
    bell.ring()                                                  // nobody left to wake twice
}

/// Against a real hub on this Mac, as `aLocalHubsStructureFire`.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SIZEUP_HUB"] != nil), .timeLimit(.minutes(1)))
func aLocalHubTells() async throws {
    let url = try #require(ProcessInfo.processInfo.environment["SIZEUP_HUB"].flatMap(URL.init(string:)))
    var news = HubClient(hub: url, credential: FixedToken("dev-local")).news().makeAsyncIterator()
    #expect(try await news.next() == .listening)
    #expect(try await news.next() != nil)                        // at the latest what it says when nothing happens
}
