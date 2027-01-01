import Foundation
import Testing
@testable import SizeUpKit

private struct NoCredential: Credential {
    func token(insteadOf _: RefusedToken?) async throws(HubFailure) -> String { "t" }
}

private actor Hub {
    var asked: [URLRequest] = []
    var status = 200
    var headers: [String: String] = [:]
    var data = Data("{}".utf8)

    func answer(_ status: Int, _ headers: [String: String] = [:], _ data: String = "{}") {
        (self.status, self.headers, self.data) = (status, headers, Data(data.utf8))
    }

    func take(_ request: URLRequest) -> (Data, URLResponse) {
        asked.append(request)
        return (data, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!)
    }

    nonisolated var source: HubMapSource {
        HubMapSource(hub: URL(string: "http://example.test")!, credential: NoCredential()) { await self.take($0) }
    }
}

private func failure(_ body: () async throws -> some Any) async -> HubFailure? {
    do {
        _ = try await body()
        return nil
    } catch { return error as? HubFailure }
}

struct HubMapSourceTests {
    @Test func eachReadAsksItsOwnPathAndHandsOnTheBytesAndTheMark() async throws {
        let hub = Hub()
        await hub.answer(200, ["ETag": "\"a1\""], "{\"x\":1}")
        for what in MapRead.allCases {
            guard case .new(let data, let etag) = try await hub.source.read(what, etag: nil) else { Issue.record("not new"); return }
            #expect(data == Data("{\"x\":1}".utf8) && etag == "\"a1\"")
        }
        let paths = await hub.asked.compactMap(\.url?.path)
        #expect(paths == ["/api/v1/map/roads", "/api/v1/map/hydrants", "/api/v1/map/firehouses", "/api/v1/map/sites"])
        let token = await hub.asked.first?.value(forHTTPHeaderField: "Authorization")
        #expect(token == "Bearer t")
    }

    @Test func theMarkIsSentBackAsItCame() async throws {
        let hub = Hub()
        await hub.answer(304)
        guard case .unchanged = try await hub.source.read(.roads, etag: "\"a1\"") else { Issue.record("not unchanged"); return }
        let sent = await hub.asked.first?.value(forHTTPHeaderField: "If-None-Match")
        #expect(sent == "\"a1\"")
    }

    @Test func busyCarriesHowLongAndNotFoundIsNotServed() async throws {
        let hub = Hub()
        await hub.answer(503, ["Retry-After": "7"])
        guard case .later(let after) = try await hub.source.read(.hydrants, etag: nil) else { Issue.record("not later"); return }
        #expect(after == 7)
        await hub.answer(404)
        let missing = await failure { try await hub.source.read(.sites, etag: nil) }
        let outlines = await failure { try await hub.source.outlineIndex(etag: nil) }
        #expect(missing == .notServed && outlines == .notServed)
    }

    @Test func aPartSaysWhereItGoes() async throws {
        let hub = Hub()
        await hub.answer(206, ["Content-Range": "bytes 2-3/10", "ETag": "\"f\""], "cd")
        guard case .part(let part) = try await hub.source.part(of: .allOutlines, from: 2, count: 2, ifRange: "\"f\"") else { Issue.record("no part"); return }
        #expect(part.start == 2 && part.total == 10 && part.etag == "\"f\"" && part.data == Data("cd".utf8))
        let asked = await hub.asked.first
        #expect(asked?.value(forHTTPHeaderField: "Range") == "bytes=2-3" && asked?.value(forHTTPHeaderField: "If-Range") == "\"f\"")
        await hub.answer(416)
        let past = await failure { try await hub.source.part(of: .allOutlines, from: 20, count: 2, ifRange: nil) }
        #expect(past == .unexpected)
    }

    @Test func theBaseMapIsNotAskedForYet() async {
        let hub = Hub()
        let info = await failure { try await hub.source.baseMapInfo() }
        let part = await failure { try await hub.source.part(of: .base(version: "v"), from: 0, count: 1, ifRange: nil) }
        let asked = await hub.asked
        #expect(info == .notServed && part == .notServed && asked.isEmpty)
    }

    /// The vendored answers read as the app reads them.
    @Test func theSpecsExamplesAreRead() throws {
        func example(_ name: String) throws -> Data {
            try Data(contentsOf: #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures")))
        }
        let roads = try MapRoads(json: example("MapRoads"))
        let shown = roads.shown(at: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(shown.drawn.count == 1 && shown.unplacedNotices.count == 1 && shown.warning != nil && shown.sources.count == 1)
        #expect(try !MapHydrants(json: example("MapHydrants")).hydrants.isEmpty)
        #expect(try !MapStations(json: example("MapFirehouses")).stations.isEmpty)
        #expect(try !MapSites(json: example("MapSites")).sites.isEmpty)
        let tile = try example("OutlineTile")
        #expect(OutlineReader.shapes(tile)?.isEmpty == false)
    }
}

private actor Switches {
    var features: [String: Bool]? = [:]
    func set(_ features: [String: Bool]?) { self.features = features }
    func ask() throws -> [String: Bool] {
        guard let features else { throw HubFailure.unreachable }
        return features
    }
}

private actor Count {
    var count = 0
    func add() { count += 1 }
}

private struct Given: MapSource {
    let hydrants: String
    func read(_ what: MapRead, etag _: String?) async throws(HubFailure) -> MapReply {
        switch what {
        case .hydrants: return .new(Data(hydrants.utf8), etag: nil)
        case .roads: throw .busy
        default: throw .notServed
        }
    }
}

@MainActor struct MapDataTests {
    private let area = MapArea(south: 10, west: 20, north: 10.01, east: 20.01)

    private var hydrants: String {
        let one = { (id: Int, lat: Double) in
            "{\"id\":\"\(id)\",\"number\":\"\",\"status\":\"in_service\",\"lat\":\(lat),\"lon\":20.005}"
        }
        let near = (0..<200).map { one($0, 10.001 + Double($0) * 0.00001) }
        return "{\"credit\":\"Example County\",\"hydrants\":[\((near + [one(999, 11)]).joined(separator: ","))]}"
    }

    private func data(_ switches: Switches, now: @escaping () -> Date = Date.init) -> MapData {
        MapData(objects: MapObjects(source: Given(hydrants: hydrants), folder: nil, now: now), files: nil,
                features: { try await switches.ask() }, now: now)
    }

    @Test func nothingWithTheSwitchOff() async {
        let switches = Switches()
        await switches.set(["map_objects": false])
        let data = data(switches)
        await data.step()
        #expect(data.objects.hydrants == nil && data.objects.roads == nil && !data.objects.isRoadsUnread && data.sites.isEmpty)
    }

    @Test func onlyTheHydrantsInViewCloseInAndNeverTooMany() async {
        let switches = Switches()
        await switches.set(["map_objects": true])
        let data = data(switches)
        await data.step()
        #expect(data.hydrants(in: area, zoom: 13).isEmpty)
        let drawn = data.hydrants(in: area, zoom: 17)
        #expect(drawn.count == MapData.mostHydrants && !drawn.contains { $0.id == "999" })
        // (closures that couldn't be read are said to be missing, never taken as none)
        #expect(data.objects.isRoadsUnread && data.objects.roadsShown == nil)
        data.forget()
        #expect(data.features == nil && data.hydrants(in: area, zoom: 17).isEmpty && !data.objects.isRoadsUnread)
    }

    @Test func aFailedAskForTheSwitchesKeepsWhatWasSaidAndIsTriedAgain() async {
        let switches = Switches()
        var time = Date(timeIntervalSince1970: 1_000_000)
        await switches.set(nil)
        let data = data(switches, now: { time })
        await data.step()
        #expect(data.features == nil)
        await switches.set(["map_objects": true])
        time += 16
        await data.step()
        #expect(data.features == ["map_objects": true])
        await switches.set(nil)
        time += 301
        await data.step()
        #expect(data.features == ["map_objects": true])
    }

    @Test func aStartWithNoNetworkKnowsWhatWasSwitchedOnUntilSignOut() async {
        let folder = FileManager.default.temporaryDirectory.appending(path: "map-data-\(UUID().uuidString)/map")
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let switches = Switches()
        let make = { MapData(objects: MapObjects(source: nil, folder: nil), files: nil, features: { try await switches.ask() }, folder: folder) }
        await switches.set(["map_objects": true])
        await make().step()
        await switches.set(nil)
        let later = make()
        #expect(later.features == ["map_objects": true])
        await later.step()
        #expect(!later.isUnanswered)
        later.forget()
        let after = make()
        #expect(after.features == nil)
        await after.step()
        #expect(after.isUnanswered)                                   // (nothing known and no answer: to be said)
        await switches.set(["map_objects": false])
        let told = make()
        await told.step()
        #expect(!told.isUnanswered)
    }

    @Test func theFilesWaitUntilTheCallsHaveLoaded() async {
        let switches = Switches()
        let asked = Count()
        let data = MapData(objects: MapObjects(source: nil, folder: nil), files: nil, features: {
            await asked.add()
            return try await switches.ask()
        })
        var looks = 0
        let keeping = Task {
            await data.keepFiles(changed: Bell(), pause: .milliseconds(1)) {
                looks += 1
                return looks > 40
            }
        }
        while looks <= 40 {
            #expect(await asked.count == 0 || looks > 40)
            try? await Task.sleep(for: .milliseconds(1))
        }
        for _ in 0..<1000 where await asked.count == 0 { try? await Task.sleep(for: .milliseconds(1)) }
        #expect(await asked.count == 1)
        keeping.cancel()
        await keeping.value
    }

    @Test func aRoadBecomesAClosureOfItsShape() throws {
        let road = "{\"id\":\"1\",\"closure\":\"full\",\"text\":\"t\",\"road\":\"Example Ave\",\"on_map\":\"shape\",\"geometry\":{\"type\":\"LineString\",\"coordinates\":[[20,10],[20.001,10]]}}"
        let roads = try MapRoads(json: Data("{\"closures\":[\(road)],\"notices\":[]}".utf8))
        let closure = MapClosure(try #require(roads.shown(at: .now).drawn.first))
        #expect(closure.isFull && closure.street == "Example Ave" && closure.lines.count == 1)
    }

    @Test func theLayersOfAViewOnlyWhatIsOnAndDrawn() throws {
        let layer = HubLayer(key: .highwayMileposts, version: "1", credit: "", spots: [.init(latitude: 10.005, longitude: 20.005, kind: "milepost", label: "3")])
        // (a file with nothing in it: no credit, no date, no lines, no marks)
        let layers = try MapLayers(data: Data("SZML\u{1}".utf8) + Data(count: 10))
        #expect(layers.marks(in: area, groups: [.highway], hub: [layer]) { _ in true }.map(\.label) == ["3"])
        #expect(layers.marks(in: area, groups: [.railroad], hub: [layer]) { _ in true }.isEmpty)
        #expect(layers.marks(in: area, groups: [.highway], hub: [layer]) { _ in false }.isEmpty)
    }
}

@Test func aRigOnlyReckonedToBeInItsFirehouseSaysSo() {
    let house = Firehouse(id: "f", name: "Example", point: Point(latitude: 10, longitude: 20))
    let place = RigPlace(id: "u", name: "E1", point: house.point, isLive: false, at: nil, isStale: false, heading: nil)
    let unit = Rig(id: "u", name: "E1", title: "", kind: "engine", status: "In quarters", since: nil, state: .available, reason: "",
                   isSpare: false, callIDs: [], isAssumed: false, isOurs: true)
    let map = AreaMap(calls: [], units: [unit], places: [place], firehouses: [house], people: [], now: Date())
    let rig = map.firehouses.first?.rigs.first
    #expect(rig?.sureness == .estimated && rig?.code == "E1?" && rig?.said == "E1, estimated")
}

@Test func whatIsSwitchedOnACallsMapStaysWithThatCall() {
    var choices = MapLayerChoices(stored: "", call: "1")
    choices.set("hydrants", false)
    let stored = choices.stored(in: "", call: "1")
    #expect(MapLayerChoices(stored: stored, call: "1").chosen == ["hydrants": false])
    #expect(MapLayerChoices(stored: stored, call: "2").chosen.isEmpty)
    // (as an earlier version kept one list for every call: not taken up)
    #expect(MapLayerChoices(stored: "{\"hydrants\":false}", call: "1").chosen.isEmpty)
}
