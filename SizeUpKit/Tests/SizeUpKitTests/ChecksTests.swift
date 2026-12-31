import Foundation
import Testing
@testable import SizeUpKit

private func file() -> URL { FileManager.default.temporaryDirectory.appending(path: "checks-\(UUID()).json") }
private let inArea = Presence.Report(inside: true, at: nil, forSeconds: nil, ageSeconds: 0)

/// The hub's route: what was taken to it, and what it does with it.
@MainActor private final class Route {
    var batches: [[CheckWire]] = []
    var outcome = CheckUpload.stored
    var failure: HubFailure?
    func wire(_ log: CheckLog) {
        log.toHub = { [weak self] batch throws(HubFailure) -> CheckUpload in
            self?.batches.append(batch)
            if let failure = self?.failure { throw failure }
            return self?.outcome ?? .stored
        }
    }
}

@Test @MainActor func allSinceTheLastSendGoOldestFirstAlsoThoseMadeWithoutSignalAndAfterARestart() async {
    let (path, route) = (file(), Route())
    let log = CheckLog(file: path)
    log.add(.circle, found: .inArea)
    log.add(.refresh, found: .inArea)
    await log.upload()                                  // (no way to the route yet: they wait)
    let next = CheckLog(file: path)
    route.wire(next)
    await next.upload()
    next.add(.opened, found: .outOfArea)
    await next.upload()
    await next.upload()
    #expect(route.batches.map { $0.map(\.woke) } == [["circle", "refresh"], ["opened"]])
}

@Test @MainActor func manyGoInSeveralRequestsOfAtMostTwentyAndFourKilobytesOldestFirst() async {
    let route = Route(), log = CheckLog(file: file())
    route.wire(log)
    for _ in 0..<45 { log.add(.circle, found: .inArea) }
    await log.upload()
    #expect(route.batches.allSatisfy { $0.count <= 20 && CheckLog.bytes($0) <= 4096 })
    let ids = route.batches.flatMap { $0.map(\.id) }
    #expect(ids.count == 45 && ids == ids.sorted())
}

@Test @MainActor func longChecksGoFewerToARequest() async {
    let route = Route(), log = CheckLog(file: file())
    route.wire(log)
    log.missing = { ["always", "refresh", "low_power"] }
    log.version = String(repeating: "9", count: 32)
    for number in 0..<20 { log.add(.circle, found: .at("example-firehouse-with-a-long-identifier-\(number)")) }
    await log.upload()
    #expect(route.batches.count > 1 && route.batches.flatMap { $0 }.count == 20)
    #expect(route.batches.allSatisfy { CheckLog.bytes($0) <= 4096 })
}

@Test @MainActor func theRestIsNotTriedAfterAFailure() async {
    let route = Route(), log = CheckLog(file: file())
    route.wire(log)
    for _ in 0..<45 { log.add(.circle, found: .inArea) }
    route.failure = .busy
    await log.upload()
    #expect(route.batches.count == 1)
}

@Test @MainActor func whatDoesNotGetThereStaysAndIsNotTriedAgainByItself() async {
    let route = Route(), log = CheckLog(file: file())
    route.wire(log)
    log.add(.circle, found: .inArea)
    route.failure = .unreachable
    await log.upload()
    #expect(route.batches.count == 1)
    route.failure = nil
    await log.upload()
    #expect(route.batches.map(\.count) == [1, 1])
}

@Test @MainActor func aRefusedBatchIsNotSentAgainAndAnOldHubIsNotAskedAgainUntilTheNextLaunch() async {
    let route = Route(), path = file(), log = CheckLog(file: path)
    route.wire(log)
    log.add(.circle, found: .inArea)
    route.outcome = .dropped
    await log.upload()
    await log.upload()
    #expect(route.batches.count == 1)
    log.add(.refresh, found: .outOfArea)
    route.outcome = .notServed
    await log.upload()
    log.add(.opened, found: .inArea)
    await log.upload()
    #expect(route.batches.count == 2)
    let next = CheckLog(file: path)
    route.wire(next)
    await next.upload()
    #expect(route.batches.map { $0.map(\.woke) } == [["circle"], ["refresh"], ["opened"]])
}

@Test @MainActor func theRowOfAWakeUnderWayWaitsForItsEndAndAChangedRowGoesAgain() async {
    let route = Route(), log = CheckLog(file: file())
    route.wire(log)
    let id = log.begin(.alert)
    await log.upload()
    #expect(route.batches.isEmpty)
    log.end(id, nil, isOn: true)
    await log.upload()
    log.sent(inArea)
    await log.upload()
    #expect(route.batches.map { $0.map(\.found) } == [["unknown"], ["area"]])
    #expect(route.batches.map { $0.map(\.told) } == [["not_sent"], ["taken"]])
    #expect(route.batches[0][0].id == route.batches[1][0].id)
}

@Test @MainActor func aCheckOlderThanAWeekIsNotSent() async {
    var time = Date(timeIntervalSince1970: 1_800_000_000)
    let route = Route(), log = CheckLog(file: file(), now: { time })
    route.wire(log)
    log.add(.circle, found: .inArea)
    time += 8 * 86400
    log.add(.opened, found: .outOfArea)
    time += 60
    await log.upload()
    #expect(route.batches.map { $0.map(\.ageS) } == [[60]])
}

@Test @MainActor func aCheckSaysWhatWasMissingTheVersionAndWhatCameBackInTheHubsKeys() async throws {
    let route = Route(), log = CheckLog(file: file())
    route.wire(log)
    var missing: [String] = []
    log.missing = { missing }
    log.version = "1.0 (99)"
    log.add(.circle, found: .at("example-1"))
    log.add(.moved, found: .inArea)
    log.replied(.failed, answer: "offline", to: inArea)
    log.add(.refresh, found: .inArea)
    log.sent(inArea)
    log.replied(.failed, to: inArea)                    // (takes nothing back)
    log.add(.alert, found: .inArea)
    missing = ["precise", "low_power"]
    log.note(.paused)
    log.sent(inArea)                                    // (a pause is no finding: said of the alert's)
    missing = ["something_new"]
    log.note(.resumed)
    log.add(.circle, found: .inArea)                    // (as the hub was last told)
    await log.upload()
    let sent = try #require(route.batches.first)
    #expect(sent.map(\.woke) == ["circle", "moved", "refresh", "alert", "opened", "opened", "circle"])
    #expect(sent.map(\.found) == ["firehouse", "area", "area", "area", "unknown", "unknown", "area"])
    #expect(sent.map(\.at) == ["example-1", nil, nil, nil, nil, nil, nil])
    #expect(sent.map(\.told) == ["not_sent", "failed", "taken", "taken", "not_sent", "not_sent", "unchanged"])
    #expect(sent.map(\.answer) == [nil, "offline", nil, nil, nil, nil, nil])
    #expect(sent.map(\.missing) == [nil, nil, nil, nil, ["precise", "low_power"], nil, nil])
    #expect(sent.map(\.event) == [nil, nil, nil, nil, "paused", "resumed", nil])
    let keys = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(sent[0])) as? [String: Any]).keys
    #expect(Set(keys) == ["id", "age_s", "woke", "found", "at", "told", "app"])
}

@Test @MainActor func theCountDoesNotStartOverAfterTheListIsEmptied() {
    var time = Date(timeIntervalSince1970: 1_800_000_000)
    let log = CheckLog(file: file(), now: { time })
    let first = log.add(.circle) ?? 0
    log.clear()
    time += 60
    #expect((log.add(.circle) ?? 0) > first)
}

@Test @MainActor func checksOfAnEarlierVersionAreRead() throws {
    let path = file()
    try Data(#"[{"id":1,"date":0,"cause":"circle","isSent":true}]"#.utf8).write(to: path)
    #expect(CheckLog(file: path).items.map(\.cause) == [.circle])
}
