import Foundation
import Testing
@testable import SizeUpKit

private let start = Date(timeIntervalSince1970: 1_800_000_000)

private func data(_ object: Any) -> Data { try! JSONSerialization.data(withJSONObject: object) }

private func road(_ id: String, closure: String = "full", on: String = "shape", type: String = "LineString",
                  coordinates: Any = [[20.0, 10.0], [20.001, 10.0]], until: Double = 1_800_003_600) -> [String: Any] {
    let geometry: Any = on == "none" ? NSNull() : ["type": type, "coordinates": coordinates] as [String: Any]
    return ["id": id, "kind": "closure", "closure": closure, "text": "Example Ave", "road": "Example Ave", "from": NSNull(), "until": until,
            "updated": NSNull(), "source": "Sample", "on_map": on, "geometry": geometry,
            "lat": on == "none" ? NSNull() : 10.0 as Any, "lon": on == "none" ? NSNull() : 20.0 as Any]
}

private func roads(_ closures: Any, changes: [String: Any] = [:]) throws -> MapRoads {
    let said: [String: Any] = ["closures": closures, "checked_at": 1_799_999_100, "local_checked": true, "not_dated": 0,
                               "sources": [["id": "a", "name": "Sample", "checked_at": 1_799_999_100, "current": true]],
                               "notices": [["incident_id": "12", "what": "Road closure", "kind": "ROAD", "title": "Road closure, Sample Rd",
                                            "from": 1_799_990_000, "until": NSNull(), "open_ended": true, "address": "Sample Rd",
                                            "on_map": "none", "lat": NSNull(), "lon": NSNull()]],
                               "truncated": [String](), "failed": [String](), "rev": "0123456789abcdef", "server_time": 1_800_000_000]
    return try MapRoads(json: data(said.merging(changes) { $1 }))
}

@Test func closuresNotKnownAreSaidSoAndNeverNone() throws {
    let shown = try roads(NSNull(), changes: ["not_dated": NSNull()]).shown(at: start)
    #expect(shown.warning == "Road closures not available" && shown.drawn.isEmpty)
    #expect(try roads([Any]()).shown(at: start).warning == nil)
}

@Test(arguments: ["not_dated", "local_checked", "sources", "truncated", "failed"])
func aListThatMayMissSomethingSaysSo(what: String) throws {
    let change: [String: Any] = ["not_dated": 1, "local_checked": false, "sources": [["current": false]], "truncated": ["closures"], "failed": ["notices"]]
    #expect(try roads([road("1")], changes: [what: change[what]!]).shown(at: start).warning == "Road closures may not be complete")
}

@Test func onlyAFullClosureIsClosedAndOneWithNoPlaceIsOnlyListed() throws {
    let ring = [[[20.0, 10.0], [20.001, 10.0], [20.001, 10.001], [20.0, 10.0]]]
    let shown = try roads([road("full"), road("area", closure: "lanes", type: "Polygon", coordinates: ring), road("nowhere", on: "none"),
                           road("lanes", closure: "lanes", on: "none"), road("over", until: 1_799_999_999)]).shown(at: start)
    #expect(shown.drawn.map(\.id) == ["full", "area"] && shown.drawn.map(\.isClosed) == [true, false])
    #expect(shown.drawn[0].shape == .lines([[Point(latitude: 10, longitude: 20), Point(latitude: 10, longitude: 20.001)]]))
    guard case .areas(let areas) = shown.drawn[1].shape else { Issue.record("no outline"); return }
    #expect(areas.count == 1 && areas[0].count == 4)
    #expect(shown.alsoClosed.map(\.id) == ["nowhere"] && shown.alsoAffected.map(\.id) == ["lanes"])
    #expect(shown.unplacedNotices.map(\.id) == ["12"] && shown.notices.isEmpty)
}

@Test func oneItemThatCantBeReadLeavesTheOthersAndSaysTheListIsShort() throws {
    let shown = try roads([road("1"), ["id": 7]]).shown(at: start)
    #expect(shown.drawn.map(\.id) == ["1"] && shown.warning == "Road closures may not be complete")
}

private func hydrants(_ status: String) -> Data {
    data(["version": "0123456789abcdef", "date": "2027-01-15", "credit": "Sample GIS",
          "hydrants": [["id": "c1", "number": "9001", "status": status, "tested_class": NSNull(), "assumed_class": "C",
                        "flow_gpm": NSNull(), "lat": 10.0, "lon": 20.0]]])
}

@Test func anOutOfServiceHydrantIsNeverDrawnAsGood() throws {
    let hydrant = try #require(try MapHydrants(json: hydrants("oos")).hydrants.first)
    let sign = HydrantSign(hydrant, isLeast: true)
    #expect(sign.isOut && !sign.isLeast && sign.rating == nil && sign.words == "OOS")
    let good = try #require(try MapHydrants(json: hydrants("in_service")).hydrants.first)
    #expect(HydrantSign(good, isLeast: false).words.isEmpty)                       // (no call: nothing said of a route)
    let strange = try #require(try MapHydrants(json: hydrants("flushing")).hydrants.first)
    #expect(HydrantSign(strange, isLeast: false).isRestricted)
}

private final class Source: MapSource, @unchecked Sendable {
    var asked: [(MapRead, String?)] = []
    var replies: [MapRead: Result<MapReply, HubFailure>] = [:]

    func read(_ what: MapRead, etag: String?) async throws(HubFailure) -> MapReply {
        asked.append((what, etag))
        return try (replies[what] ?? .failure(.unreachable)).get()
    }
}

private final class Ticks { var now = start }

@MainActor private func folder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "map-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

private let on = ["map_objects": true, "site_info": true]

@MainActor @Test func withoutTheFeatureNothingIsAsked() async {
    let source = Source()
    let objects = MapObjects(source: source, folder: nil)
    await objects.readDue(features: ["site_info": true])
    #expect(source.asked.isEmpty)
    await objects.readDue(features: ["map_objects": true])
    #expect(source.asked.map(\.0) == [.roads, .hydrants, .firehouses])                  // (no sites without site_info)
}

@MainActor @Test func theHydrantsAreAskedAgainEveryMinuteByTheirMark() async {
    let source = Source(), clock = Ticks()
    source.replies[.hydrants] = .success(.new(hydrants("oos"), etag: "\"a\""))
    let objects = MapObjects(source: source, folder: nil) { clock.now }
    await objects.readDue(features: on)
    source.replies[.hydrants] = .success(.unchanged)
    clock.now += 59
    await objects.readDue(features: on)
    #expect(source.asked.filter { $0.0 == .hydrants }.count == 1)
    clock.now += 1
    await objects.readDue(features: on)
    #expect(source.asked.filter { $0.0 == .hydrants }.map(\.1) == [nil, "\"a\""])
    #expect(objects.hydrants?.hydrants.count == 1 && objects.confirmed[.hydrants] == clock.now && objects.oldSince(.hydrants) == nil)
}

@MainActor @Test func withNoSignalTheKeptCopyShowsItsAge() async throws {
    let source = Source(), clock = Ticks(), place = try folder()
    defer { try? FileManager.default.removeItem(at: place) }
    source.replies[.hydrants] = .success(.new(hydrants("oos"), etag: "\"a\""))
    await MapObjects(source: source, folder: place) { clock.now }.readDue(features: on)
    clock.now += 3600
    let later = MapObjects(source: nil, folder: place) { clock.now }
    // (megabytes: not read as the app starts, on the main thread, but when asked for)
    #expect(later.hydrants == nil)
    await later.loadKept()
    #expect(later.hydrants?.hydrants.first?.status == .outOfService)
    #expect(later.oldSince(.hydrants) == start)
    later.forget()
    let after = MapObjects(source: nil, folder: place) { clock.now }
    await after.loadKept()
    #expect(after.hydrants == nil)
}

@MainActor @Test func aFailedAskKeepsWhatWasReadAndABusyHubIsAskedSoon() async {
    let source = Source(), clock = Ticks()
    source.replies[.hydrants] = .success(.new(hydrants("in_service"), etag: nil))
    source.replies[.sites] = .failure(.busy)
    let objects = MapObjects(source: source, folder: nil) { clock.now }
    await objects.readDue(features: on)
    source.replies[.hydrants] = .success(.new(Data("?".utf8), etag: "\"b\""))
    clock.now += 61
    await objects.readDue(features: on)
    #expect(objects.hydrants?.hydrants.count == 1 && objects.confirmed[.hydrants] == start)
    source.asked = []
    clock.now += 11
    await objects.readDue(features: on)
    #expect(source.asked.map(\.0) == [.sites])
}

@MainActor @Test func whatTheHubNoLongerServesIsNotShown() async {
    let source = Source(), clock = Ticks()
    source.replies[.hydrants] = .success(.new(hydrants("in_service"), etag: nil))
    let objects = MapObjects(source: source, folder: nil) { clock.now }
    await objects.readDue(features: on)
    source.replies[.hydrants] = .failure(.notServed)
    clock.now += 61
    await objects.readDue(features: on)
    #expect(objects.hydrants == nil)
}

@MainActor @Test(arguments: [(3.0, 3.0), (600, 60)])
func itAsksAgainWhenTheAnswerSaidTo(said: Double, waits: Double) async {
    let source = Source(), clock = Ticks()
    source.replies[.roads] = .success(.later(after: said))
    let objects = MapObjects(source: source, folder: nil) { clock.now }
    await objects.readDue(features: on)
    source.asked = []
    clock.now += waits - 1
    await objects.readDue(features: on)
    #expect(!source.asked.contains { $0.0 == .roads })
    clock.now += 1
    await objects.readDue(features: on)
    #expect(source.asked.contains { $0.0 == .roads })
}

@MainActor @Test func aNewerAnswerThatCouldNotBeWrittenNeverFreshensTheOldCopy() async throws {
    let source = Source(), clock = Ticks(), place = try folder()
    let file = place.appending(path: "map-hydrants.json")
    defer {
        try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: file.path)
        try? FileManager.default.removeItem(at: place)
    }
    source.replies[.hydrants] = .success(.new(hydrants("in_service"), etag: "\"a\""))
    let objects = MapObjects(source: source, folder: place) { clock.now }
    await objects.readDue(features: on)
    try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: file.path)     // (as on a full disk)
    source.replies[.hydrants] = .success(.new(hydrants("oos"), etag: "\"b\""))
    clock.now += 3600
    await objects.readDue(features: on)
    source.replies[.hydrants] = .success(.unchanged)
    clock.now += 60
    await objects.readDue(features: on)
    #expect(objects.hydrants?.hydrants.first?.status == .outOfService && objects.oldSince(.hydrants) == nil)
    let later = MapObjects(source: nil, folder: place) { clock.now }
    await later.loadKept()
    #expect(later.hydrants?.hydrants.first?.status == .inService)
    #expect(later.oldSince(.hydrants) != nil)
}

@MainActor @Test(arguments: [HubFailure.signInNeeded, .accountInactive])
func nothingIsKeptOnceThePhoneIsRefused(failure: HubFailure) async throws {
    let source = Source(), clock = Ticks(), place = try folder()
    defer { try? FileManager.default.removeItem(at: place) }
    source.replies[.hydrants] = .success(.new(hydrants("oos"), etag: nil))
    let objects = MapObjects(source: source, folder: place) { clock.now }
    await objects.readDue(features: on)
    source.replies[.roads] = .failure(failure)
    clock.now += 60
    await objects.readDue(features: on)
    let after = MapObjects(source: nil, folder: place)
    await after.loadKept()
    #expect(objects.hydrants == nil && after.hydrants == nil)
}

@MainActor @Test func featuresNotYetReadChangeNothing() async {
    let source = Source()
    source.replies[.hydrants] = .success(.new(hydrants("oos"), etag: nil))
    let objects = MapObjects(source: source, folder: nil)
    await objects.readDue(features: on)
    await objects.readDue(features: [:])
    await objects.readDue(features: nil)
    #expect(objects.hydrants != nil)
    await objects.readDue(features: ["map_objects": false])
    #expect(objects.hydrants == nil)
}

@Test func anAnswerWithNoHydrantThatCanBeReadIsNoList() {
    for list in [[Any](), [["id": 1]]] {
        #expect(throws: (any Error).self) { try MapHydrants(json: data(["version": "v", "credit": "Sample GIS", "hydrants": list])) }
    }
}

@Test func whatWasCheckedGoesWithTheList() throws {
    let shown = try roads([Any](), changes: [
        "coverage": "Road closures checked with Example source.",
        "sources": [["id": "a", "name": "Example source", "checked_at": 1_799_999_100, "current": true, "closures": true],
                    ["id": "b", "name": "Example village", "checked_at": NSNull(), "current": true, "closures": false]],
    ]).shown(at: start)
    #expect(shown.coverage == "Road closures checked with Example source." && shown.warning == nil)
    #expect(shown.sources.map(\.canListClosures) == [true, false] && shown.sources[1].checkedAt == nil)
}

@Test func noticesThatFailedAreSaid() throws {
    let both: [String: Any] = ["notices": NSNull(), "failed": ["notices"]]
    #expect(try roads(NSNull(), changes: both).shown(at: start).warning == "Road closures and notices not available")
    #expect(try roads([Any](), changes: both).shown(at: start).warning == "Notices not available")
}

@MainActor @Test func anOldListOfClosuresSaysSo() async throws {
    let source = Source(), clock = Ticks()
    let answer = data(["closures": [Any](), "notices": [Any](), "local_checked": true, "not_dated": 0])
    source.replies[.roads] = .success(.new(answer, etag: nil))
    let objects = MapObjects(source: source, folder: nil) { clock.now }
    await objects.readDue(features: on)
    #expect(objects.roadsShown?.warning == nil)
    source.replies[.roads] = .failure(.unreachable)
    clock.now += 151
    await objects.readDue(features: on)
    #expect(objects.roadsShown?.warning == "Road closures may not be complete")
}

@MainActor @Test func theFolderForTheKeptCopiesIsMadeWhenItIsMissing() async throws {
    let source = Source()
    let place = FileManager.default.temporaryDirectory.appending(path: "map-\(UUID().uuidString)/map")
    defer { try? FileManager.default.removeItem(at: place.deletingLastPathComponent()) }
    source.replies[.hydrants] = .success(.new(hydrants("oos"), etag: nil))
    await MapObjects(source: source, folder: place).readDue(features: on)
    let later = MapObjects(source: nil, folder: place)
    await later.loadKept()
    #expect(later.hydrants?.hydrants.count == 1)
}

@MainActor @Test func withTheFeatureOffItIsClearedOnceAndNotAtEveryTurn() async throws {
    let place = try folder()
    defer { try? FileManager.default.removeItem(at: place) }
    let file = place.appending(path: "map-hydrants.json")
    try Data("old".utf8).write(to: file)
    let objects = MapObjects(source: Source(), folder: place)
    await objects.readDue(features: ["map_objects": false])
    #expect(!FileManager.default.fileExists(atPath: file.path))
    try Data("seen".utf8).write(to: file)                                          // (left alone from then on)
    await objects.readDue(features: ["map_objects": false])
    #expect(FileManager.default.fileExists(atPath: file.path))
}

@MainActor @Test func closuresNotConfirmedForAnHourAreListedWithTheirTimeAndNotDrawnAsClosed() async throws {
    let source = Source(), clock = Ticks()
    let answer = data(["closures": [road("full", until: 1_800_100_000), road("lanes", closure: "lanes", until: 1_800_100_000)],
                       "notices": [Any](), "local_checked": true, "not_dated": 0])
    source.replies[.roads] = .success(.new(answer, etag: nil))
    let objects = MapObjects(source: source, folder: nil) { clock.now }
    await objects.readDue(features: on)
    #expect(objects.roadsShown?.since == nil)
    source.replies[.roads] = .failure(.unreachable)
    clock.now += 1800
    await objects.readDue(features: on)
    #expect(objects.roadsShown?.since == start && objects.roadsShown?.drawn.map(\.id) == ["full", "lanes"])
    clock.now += 1801
    let shown = try #require(objects.roadsShown)
    #expect(shown.drawn.map(\.id) == ["lanes"] && shown.alsoClosed.map(\.id) == ["full"] && shown.since == start)
}

@MainActor @Test func hydrantsNeverReadAreSaidToBeMissing() async {
    let source = Source(), clock = Ticks()
    let objects = MapObjects(source: source, folder: nil) { clock.now }
    await objects.readDue(features: on)
    #expect(objects.isHydrantsUnread && objects.isRoadsUnread)
    source.replies[.hydrants] = .failure(.notServed)                               // (none here: nothing to say)
    clock.now += 61
    await objects.readDue(features: on)
    #expect(!objects.isHydrantsUnread)
}

@Test func theFixturesHoldNoRealCredit() throws {
    let folder = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
    for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) where file.pathExtension == "json" {
        #expect(!String(decoding: try Data(contentsOf: file), as: UTF8.self).contains("County GIS"), "\(file.lastPathComponent)")
    }
}

@Test func aListWithNoWordOfWhenItWasConfirmedIsASavedCopyAndOld() throws {
    let clock = Date(timeIntervalSince1970: 1_800_000_000)
    let answer = data(["closures": [road("full", until: 1_800_100_000)], "notices": [Any](), "local_checked": true, "not_dated": 0])
    let shown = try MapRoads(json: answer).shown(at: clock, oldSince: .distantPast)
    #expect(shown.since == nil && shown.isSavedCopy && shown.drawn.isEmpty && shown.alsoClosed.map(\.id) == ["full"])
    #expect(try !MapRoads(json: answer).shown(at: clock, oldSince: clock).isSavedCopy)
}

@Test func theNoteAboveACallsMapNamesTheClosures() throws {
    let road = try MapRoads(json: Data(#"{"closures": [], "notices": [], "sources": []}"#.utf8))
    #expect(road.shown(at: Date(timeIntervalSince1970: 0)).note { _ in "18:40" } == nil)
    let old = road.shown(at: Date(timeIntervalSince1970: 1000), oldSince: Date(timeIntervalSince1970: 0))
    #expect(old.note { _ in "18:40" } == "Road closures may not be complete. Road closures as of 18:40")
    let saved = road.shown(at: Date(timeIntervalSince1970: 1000), oldSince: .distantPast)
    #expect(saved.note { _ in "18:40" } == "Road closures may not be complete. Road closures: saved copy")
}
