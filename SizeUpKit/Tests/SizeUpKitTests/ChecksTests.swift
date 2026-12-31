import Foundation
import Testing
@testable import SizeUpKit

private func file() -> URL { FileManager.default.temporaryDirectory.appending(path: "checks-\(UUID()).json") }
private let inArea = Presence.Report(inside: true, at: nil, forSeconds: nil, ageSeconds: 0)
private func body(_ name: String) throws -> Data { try JSONSerialization.data(withJSONObject: fixture(name)) }

/// The hub's route: what was taken to it, and what it does with it.
@MainActor private final class Route {
    var batches: [[CheckWire]] = []
    var outcome = CheckUpload.stored
    var failure: HubFailure?
    /// Nothing held apart unless a test says so.
    func wire(_ log: CheckLog) {
        log.apart = (0, 0)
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

@Test @MainActor func manyGoOneRequestAtATimeOfAtMostTwentyAndFourKilobytesOldestFirst() async {
    let route = Route(), log = CheckLog(file: file())
    route.wire(log)
    for _ in 0..<45 { log.add(.circle, found: .inArea) }
    await log.upload()
    #expect(route.batches.count == 1)
    for _ in 0..<5 { await log.upload() }
    #expect(route.batches.allSatisfy { $0.count <= 20 && CheckLog.bytes($0) <= 4096 })
    let ids = route.batches.flatMap { $0.map(\.id) }
    #expect(ids.count == 45 && ids == ids.sorted())
}

@Test @MainActor func batchesAreAMinuteApartBehindTheScreenAndFiveSecondsInFront() async {
    var time = Date(timeIntervalSince1970: 1_800_000_000)
    let route = Route(), log = CheckLog(file: file(), now: { time })
    route.wire(log)
    log.apart = (60, 5)
    for _ in 0..<100 { log.add(.circle, found: .inArea) }
    await log.upload()
    time += 59
    await log.upload()
    #expect(route.batches.count == 1)
    time += 1
    await log.upload()
    #expect(route.batches.count == 2)
    time += 4
    await log.upload(inFront: true)
    #expect(route.batches.count == 2)
    time += 1
    await log.upload(inFront: true)
    #expect(route.batches.count == 3)
}

@Test @MainActor func afterABusyHubNothingGoesUntilAnotherWake() async {
    var time = Date(timeIntervalSince1970: 1_800_000_000)
    let route = Route(), log = CheckLog(file: file(), now: { time })
    route.wire(log)
    log.add(.circle, found: .inArea)
    route.failure = .busy
    await log.upload(inFront: true)
    route.failure = nil
    time += 3600
    await log.upload(inFront: true)
    #expect(route.batches.count == 1)
    log.cameToFront()
    await log.upload(inFront: true)
    #expect(route.batches.count == 2)
}

@Test @MainActor func longChecksGoFewerToARequest() async {
    let route = Route(), log = CheckLog(file: file())
    route.wire(log)
    log.missing = { ["always", "refresh", "low_power"] }
    log.version = String(repeating: "9", count: 32)
    for number in 0..<20 { log.add(.circle, found: .at("example-firehouse-with-a-long-identifier-\(number)")) }
    for _ in 0..<5 { await log.upload() }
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

private func refusing(_ status: Int) -> FakeHub {
    status == 0 ? FakeHub(error: URLError(.notConnectedToInternet))
        : FakeHub(status, Data(#"{"error":{"code":"x","message":"x"}}"#.utf8), retryAfter: status == 429 || status == 503 ? "30" : nil)
}

/// 0: no signal.
@Test(arguments: [0, 429, 503]) @MainActor func aBatchThatDidNotGetThereIsKeptAndGoesAtALaterWake(status: Int) async throws {
    let (path, away) = (file(), refusing(status))
    let log = CheckLog(file: path)
    log.add(.circle, found: .inArea)
    log.send(over: away.client())
    await log.upload()
    #expect(await away.asked?.path == "/api/v1/me/area/checks")
    let (next, hub) = (CheckLog(file: path), FakeHub(200, try body("AreaChecksResult")))
    next.send(over: hub.client())
    await next.upload()
    let sent = try #require(try JSONSerialization.jsonObject(with: await hub.sent) as? [String: Any])
    let checks = try #require(sent["checks"] as? [[String: Any]])
    #expect(checks.count == 1 && checks[0]["woke"] as? String == "circle" && checks[0]["found"] as? String == "area")
    #expect(await hub.asked?.method == .put)
}

@Test(arguments: [400, 404, 409]) @MainActor func aBatchTheHubRefusesIsDropped(status: Int) async throws {
    let (path, refused) = (file(), refusing(status))
    let log = CheckLog(file: path)
    log.add(.circle, found: .inArea)
    log.send(over: refused.client())
    await log.upload()
    #expect(await refused.asked != nil)
    let (next, hub) = (CheckLog(file: path), FakeHub(200, try body("AreaChecksResult")))
    next.send(over: hub.client())
    await next.upload()
    #expect(await hub.asked == nil)
}

/// The version this project builds with, and what goes to the hub for it, against the spec's own pattern.
@Test @MainActor func theVersionSentForThisBuildIsOneTheHubTakes() async throws {
    let root = URL(filePath: #filePath).appending(path: "../../../..").standardized
    func read(_ path: String) throws -> String { try String(contentsOf: root.appending(path: path), encoding: .utf8) }
    let spec = try read("SizeUpKit/Sources/SizeUpAPI/openapi.yaml")
    let schema = try #require(spec.range(of: "\n    AreaChecksWrite:\n"))
    let line = try #require(spec[schema.upperBound...].firstMatch(of: /\n +app:\n(?: +.*\n)*? +pattern: (.+)\n/))
    let pattern = try Regex(String(line.1))
    let project = try read("Sizeup.xcodeproj/project.pbxproj")
    let versions = Set(project.matches(of: /MARKETING_VERSION = ([^;]+);/).map { String($0.1) })
    var builds = Set(project.matches(of: /CURRENT_PROJECT_VERSION = ([^;]+);/).map { String($0.1) })
    #expect(!versions.isEmpty && !builds.isEmpty)
    builds.formUnion(["55", "1234"])                                        // (App Store Connect numbers what testers get)
    for version in versions {
        for build in builds {
            let route = Route(), log = CheckLog(file: file())
            route.wire(log)
            log.version = try #require(CheckLog.version(of: ["CFBundleShortVersionString": version, "CFBundleVersion": build]))
            log.add(.circle, found: .inArea)
            await log.upload()
            let sent = try #require(route.batches.first?.first?.app)
            #expect(sent == "\(version) (\(build))")
            #expect(try pattern.wholeMatch(in: sent) != nil, "\(sent)")
        }
    }
    // (and with nothing set)
    #expect(try pattern.wholeMatch(in: "0") != nil)
    #expect(try pattern.wholeMatch(in: "a build of my own") == nil)
}
