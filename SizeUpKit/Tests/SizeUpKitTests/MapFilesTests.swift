import CryptoKit
import Foundation
import Testing
import zlib
@testable import SizeUpKit

private let begin = Date(timeIntervalSince1970: 1_800_000_000)

private func json(_ object: Any) -> Data { try! JSONSerialization.data(withJSONObject: object) }

/// An invented tile, after the hub's vector.
private func tile(x: Int = 17294, version: String = "v1", id: String = "buildings/1001", changes: [String: Any] = [:]) -> [String: Any] {
    let tile: [String: Any] = [
        "z": 15, "x": x, "y": 14525, "format": "delta-1", "origin": [9.997559, 19.993998], "scale": 1_000_000, "version": version,
        "buildings": [["id": id, "p": [[2941, 6502, 400, 0, 0, 300, -400, 0], [3041, 6602, 0, 100, 100, 0, 0, -100]],
                       "more": [[[3641, 6502, 100, 0, 0, 100, -100, 0]]], "n": [["40", 3141, 6652], ["42"]]]],
        "driveways": [Any](), "parking": [Any](), "walls": [["id": "w1", "p": [2941, 6902, 200, 0, 200, 0]]],
    ]
    return tile.merging(changes) { $1 }
}

private func near(_ a: Point?, _ longitude: Double, _ latitude: Double) -> Bool {
    guard let a else { return false }
    return abs(a.longitude - longitude) < 1e-7 && abs(a.latitude - latitude) < 1e-7
}

@Test func aTileIsReadAsTheHubsVectorSaysIt() throws {
    let shapes = try #require(OutlineReader.shapes(json(tile())))
    #expect(shapes.map(\.id) == ["buildings/1001", "buildings/1001", "w1"] && shapes.map(\.kind) == [.building, .building, .wall])
    #expect(shapes[0].rings.map(\.count) == [4, 4] && shapes[1].rings.map(\.count) == [4] && shapes[2].rings.map(\.count) == [3])
    #expect(near(shapes[0].rings[0][0], 10.0005, 20.0005) && near(shapes[0].rings[0][2], 10.0009, 20.0008))
    #expect(shapes[0].number == "40" && near(shapes[0].numberAt, 10.0007, 20.00065))
    #expect(shapes[0].numbers.map(\.label) == ["40", "42"] && shapes[0].numbers[1].at == nil && shapes[1].numbers.isEmpty)
}

@Test func nonsenseInATileGivesLessAndNeverACrash() {
    let bad: [Any] = [["id": "a", "p": [[1, 2, 3]]], ["id": "b", "p": [[Int.max, 0, Int.max, 0, 1, 1]]], ["id": "c", "p": 5],
                      ["id": "d", "p": [[900_000_000, 0, 1, 0, 0, 1]]], ["p": [[0, 0, 1, 0, 0, 1]]], "x",
                      ["id": "e", "p": [Array(repeating: 1, count: 30_000)]], ["id": "f", "p": [[0, 0, 1, 0, 0, 1]], "n": [[1], ["9", "x", 2]]]]
    let shapes = OutlineReader.shapes(json(tile(changes: ["buildings": bad, "walls": "no"])))
    #expect(shapes?.map(\.id) == ["f"] && shapes?.first?.numbers == [OutlineShape.Number(label: "9", at: nil)])
    for changes: [String: Any] in [["scale": 0], ["format": "delta-2"], ["origin": [1.0]], ["origin": [999.0, 0.0]]] {
        #expect(OutlineReader.shapes(json(tile(changes: changes))) == nil)
    }
    #expect(OutlineReader.shapes(Data("{".utf8)) == nil)
}

private func gzip(_ data: Data) -> Data {
    var stream = z_stream(), input = [UInt8](data), output = [UInt8](repeating: 0, count: data.count + 1024)
    deflateInit2_(&stream, 6, Z_DEFLATED, 31, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
    defer { deflateEnd(&stream) }
    let made = input.withUnsafeMutableBufferPointer { from in
        output.withUnsafeMutableBufferPointer { to in
            stream.next_in = from.baseAddress
            stream.avail_in = uInt(from.count)
            stream.next_out = to.baseAddress
            stream.avail_out = uInt(to.count)
            deflate(&stream, Z_FINISH)
            return to.count - Int(stream.avail_out)
        }
    }
    return Data(output[0..<made])
}

@Test func unpackingStopsAtItsLimitAndAtACutFile() {
    let plain = Data(repeating: 7, count: 100_000), packed = gzip(plain)
    #expect(inflated(packed, window: 31, limit: 100_000) == plain)
    #expect(inflated(packed, window: 31, limit: 99_999) == nil)
    #expect(inflated(packed.prefix(packed.count - 4), window: 31, limit: 200_000) == nil)
    #expect(inflated(Data("not packed".utf8), window: 31, limit: 100) == nil)
}

private final class Hub: MapFileSource, @unchecked Sendable {
    var base = Data(), version = "00000000000000aa", sha: String?
    var tiles: [Int: [String: Any]] = [:]
    var failure: HubFailure?
    var asked: [String] = []
    var chunk = 1000
    var onPart: (() -> Void)?
    var onTile: (() -> Void)?
    var isAllDamaged = false, areTilesGone = false
    var said: Int?

    func baseMapInfo() async throws(HubFailure) -> MapAnswer {
        asked.append("info")
        if let failure { throw failure }
        let hash = SHA256.hash(data: base).map { String(format: "%02x", $0) }.joined()
        return .new(json(["version": version, "bytes": said ?? base.count, "sha256": sha ?? hash]), etag: nil)
    }

    func outlineIndex(etag: String?) async throws(HubFailure) -> MapAnswer {
        asked.append("index")
        if let failure { throw failure }
        let listed: [[String: Any]] = tiles.sorted { $0.key < $1.key }.map {
            ["x": $0.key, "y": 14525, "version": $0.value["version"]!, "bytes": 1, "bbox": [10.0, 20.0, 10.001, 20.001]]
        }
        let mark = listed.map { "\($0["x"]!)\($0["version"]!)" }.joined()
        if etag == mark { return .unchanged }
        return .new(json(["z": 15, "format": "delta-1", "date": "2027-01-15", "credit": "Sample GIS", "tiles": listed]), etag: mark)
    }

    func outlineTile(x: Int, y: Int) async throws(HubFailure) -> MapAnswer {
        asked.append("tile \(x)")
        onTile?()
        guard !areTilesGone, let tile = tiles[x] else { throw .notServed }
        return .new(json(tile), etag: nil)
    }

    func part(of what: MapDownload, from start: Int, count: Int, ifRange: String?) async throws(HubFailure) -> MapPartAnswer {
        let data = what != .allOutlines ? base
            : isAllDamaged ? Data("damaged".utf8) : gzip(json(["z": 15, "format": "delta-1", "tiles": Array(tiles.values)]))
        let etag = what == .allOutlines ? "all" : version
        asked.append((what == .allOutlines ? "all" : "base") + " \(start)")
        onPart?()
        let from = ifRange != nil && ifRange != etag ? 0 : start
        guard from < data.count else { throw .unexpected }
        return .part(MapPart(data: data.dropFirst(from).prefix(chunk).map(\.self).data, start: from, total: data.count, etag: etag))
    }
}

private extension [UInt8] { var data: Data { Data(self) } }

private final class Phone: @unchecked Sendable {
    var now = begin, expensive = false, lowPower = false, constrained = false
    var call: Date?
}

private func files(_ hub: Hub, _ phone: Phone, at folder: URL) -> MapFiles {
    MapFiles(folder: folder, source: hub, conditions: { MapFetchConditions(isExpensive: phone.expensive, isLowPower: phone.lowPower, callCameAt: phone.call, isConstrained: phone.constrained) },
             now: { phone.now })
}

private func room() -> URL { FileManager.default.temporaryDirectory.appending(path: "mapfiles-\(UUID().uuidString)") }
private let both = ["map_base": true, "map_outlines": true]
private let bytes = Data((0..<3500).map { UInt8($0 % 251) })

@Test func theBaseMapComesInPiecesAndIsSwappedInWhole() async throws {
    let hub = Hub(), phone = Phone(), folder = room()
    defer { try? FileManager.default.removeItem(at: folder) }
    hub.base = bytes
    let kept = files(hub, phone, at: folder)
    #expect(await kept.baseMap() == nil)
    await kept.update(features: ["map_base": true])
    let first = try #require(await kept.baseMap())
    #expect(try Data(contentsOf: first) == bytes)
    #expect(hub.asked == ["info", "base 0", "base 1000", "base 2000", "base 3000"])
    #expect(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    hub.asked = []
    await kept.update(features: ["map_base": true])
    #expect(hub.asked.isEmpty)                                                  // (once a day)

    hub.version = "00000000000000bb"
    hub.base = Data(bytes.reversed())
    phone.now += 86_400
    phone.expensive = true
    await kept.update(features: ["map_base": true])
    let still = await kept.baseMap()
    #expect(hub.asked == ["info"] && still == first)                             // (not over mobile data: there is one)
    phone.expensive = false
    await kept.update(features: ["map_base": true])
    let second = try #require(await kept.baseMap())
    #expect(try second != first && Data(contentsOf: second) == hub.base)
    await kept.update(features: ["map_base": true])
    #expect(!FileManager.default.fileExists(atPath: first.path))
}

@Test func aDownloadGoesOnWhereItBrokeAndAWrongOneIsNeverUsed() async throws {
    let hub = Hub(), phone = Phone(), folder = room()
    defer { try? FileManager.default.removeItem(at: folder) }
    hub.base = bytes
    hub.onPart = { if hub.asked.last == "base 1000" { phone.call = phone.now } }      // a call comes in
    await files(hub, phone, at: folder).update(features: ["map_base": true])
    #expect(hub.asked == ["info", "base 0", "base 1000"])
    hub.asked = []
    hub.onPart = nil
    let later = files(hub, phone, at: folder)                                          // the app started anew
    phone.now += 59
    await later.update(features: ["map_base": true])
    #expect(hub.asked.isEmpty)
    phone.now += 1
    await later.update(features: ["map_base": true])
    #expect(hub.asked == ["info", "base 2000", "base 3000"])
    let whole = try #require(await later.baseMap())
    #expect(try Data(contentsOf: whole) == bytes)

    hub.version = "00000000000000cc"
    hub.sha = String(repeating: "0", count: 64)
    phone.now += 86_400
    let good = await later.baseMap()
    await later.update(features: ["map_base": true])
    #expect(await later.baseMap() == good)
}

@Test(arguments: [(15_000_000, true), (15_000_001, false)])
func aLargeFirstBaseMapWaitsForWiFi(size: Int, overMobile: Bool) async {
    let hub = Hub(), phone = Phone(), folder = room()
    defer { try? FileManager.default.removeItem(at: folder) }
    (hub.base, hub.said, phone.expensive) = (bytes, size, true)
    await files(hub, phone, at: folder).update(features: ["map_base": true])
    #expect(hub.asked.contains("base 0") == overMobile)
}

@Test func inLowDataModeNoFileIsFetchedAndWhatIsHereStays() async throws {
    let hub = Hub(), phone = Phone(), folder = room()
    defer { try? FileManager.default.removeItem(at: folder) }
    (hub.base, phone.constrained) = (bytes, true)
    let kept = files(hub, phone, at: folder)
    await kept.update(features: both)
    #expect(hub.asked.isEmpty)                                                  // (the first ones too)
    phone.constrained = false
    await kept.update(features: ["map_base": true])
    let first = try #require(await kept.baseMap())
    (hub.version, phone.constrained, hub.asked) = ("00000000000000bb", true, [])
    phone.now += 86_400
    await kept.update(features: both)
    let still = await kept.baseMap()
    #expect(hub.asked.isEmpty && still == first)
}

@Test func nothingIsFetchedInLowPowerAndAMissingFileKeepsTheCopy() async {
    let hub = Hub(), phone = Phone(), folder = room()
    defer { try? FileManager.default.removeItem(at: folder) }
    hub.base = bytes
    let kept = files(hub, phone, at: folder)
    phone.lowPower = true
    await kept.update(features: both)
    #expect(hub.asked.isEmpty)
    phone.lowPower = false
    phone.expensive = true
    await kept.update(features: ["map_base": true])                               // (mobile data: there is none yet)
    #expect(await kept.baseMap() != nil)
    hub.failure = .notServed
    phone.now += 86_400
    await kept.update(features: ["map_base": true])
    #expect(await kept.baseMap() != nil)
}

@Test func outlinesComeWholeOnceThenOnlyWhatChanged() async {
    let hub = Hub(), phone = Phone(), folder = room()
    defer { try? FileManager.default.removeItem(at: folder) }
    hub.chunk = 100_000
    hub.tiles = [1: tile(x: 1, id: "buildings/1"), 2: tile(x: 2, id: "buildings/2")]
    let kept = files(hub, phone, at: folder)
    await kept.update(features: ["map_outlines": true])
    #expect(hub.asked == ["index", "all 0"])
    let all = await kept.shapes(south: 19, west: 9, north: 21, east: 11)
    #expect(Set(all.map(\.id)) == ["buildings/1", "buildings/2", "w1"])
    #expect(await kept.outlineCredit() == "Sample GIS")
    #expect(await kept.shapes(south: 0, west: 0, north: 1, east: 1).isEmpty)

    hub.asked = []
    phone.now += 86_400
    await kept.update(features: ["map_outlines": true])
    #expect(hub.asked == ["index"])                                                 // (unchanged)
    hub.asked = []
    hub.tiles = [1: tile(x: 1, version: "v2", id: "buildings/11")]
    phone.now += 86_400
    await kept.update(features: ["map_outlines": true])
    #expect(hub.asked == ["index", "tile 1"])
    #expect(Set(await kept.shapes(south: 19, west: 9, north: 21, east: 11).map(\.id)) == ["buildings/11", "w1"])
}

@Test func aDamagedTileIsDroppedAndAskedForAgain() async throws {
    let hub = Hub(), phone = Phone(), folder = room()
    defer { try? FileManager.default.removeItem(at: folder) }
    hub.chunk = 100_000
    hub.tiles = [1: tile(x: 1)]
    let kept = files(hub, phone, at: folder)
    await kept.update(features: ["map_outlines": true])
    try Data("damaged".utf8).write(to: folder.appending(path: "tile-1-14525.z"))
    #expect(await kept.shapes(south: 19, west: 9, north: 21, east: 11).isEmpty)
    hub.asked = []
    await kept.update(features: ["map_outlines": true])
    #expect(hub.asked == ["index", "all 0"])
}

@Test(arguments: [HubFailure.signInNeeded, .accountInactive])
func nothingIsLeftWhenThePhoneIsRefused(failure: HubFailure) async {
    let hub = Hub(), phone = Phone(), folder = room()
    defer { try? FileManager.default.removeItem(at: folder) }
    hub.base = bytes
    hub.tiles = [1: tile(x: 1)]
    hub.chunk = 100_000
    let kept = files(hub, phone, at: folder)
    await kept.update(features: both)
    hub.failure = failure
    phone.now += 86_400
    await kept.update(features: both)
    let left = await kept.baseMap()
    #expect(left == nil && !FileManager.default.fileExists(atPath: folder.path))
}

@Test func signingOutWhileAFileComesLeavesNothing() async {
    let hub = Hub(), phone = Phone(), folder = room()
    hub.base = bytes
    let kept = files(hub, phone, at: folder)
    hub.onPart = { if hub.asked.last == "base 1000" { Task { await kept.forget() } } }
    await kept.update(features: ["map_base": true])
    try? await Task.sleep(for: .milliseconds(100))
    #expect(await kept.baseMap() == nil)
}

/// A file that can't be written over, as on a full disk.
private func lock(_ file: URL, _ isLocked: Bool = true) throws {
    try FileManager.default.setAttributes([.immutable: isLocked], ofItemAtPath: file.path)
}

private func map(_ byte: UInt8) -> Data {
    // (a PMTiles header with every part empty, at the start)
    var data = Data("PMTiles".utf8) + [3]
    data += Data(repeating: 0, count: 119)
    return data + Data(repeating: byte, count: 2000)
}

@Test func aStateThatCantBeWrittenLosesNoMap() async throws {
    let hub = Hub(), phone = Phone(), folder = room()
    let state = folder.appending(path: "state.json")
    defer {
        try? lock(state, false)
        try? FileManager.default.removeItem(at: folder)
    }
    hub.base = map(1)
    let kept = files(hub, phone, at: folder)
    await kept.update(features: ["map_base": true])
    try lock(state)
    hub.version = "00000000000000bb"
    hub.base = map(2)
    for _ in 0..<2 {
        phone.now += 86_400
        await kept.update(features: ["map_base": true])
    }
    let file = try #require(await files(hub, phone, at: folder).baseMap())
    #expect(try Data(contentsOf: file) == map(1))
}

@Test(arguments: ["not json", "{}", "{\"base\": 7, \"tiles\": []}"])
func aStateThatCantBeReadHidesNoGoodMap(written: String) async throws {
    let hub = Hub(), phone = Phone(), folder = room()
    defer { try? FileManager.default.removeItem(at: folder) }
    hub.base = map(1)
    await files(hub, phone, at: folder).update(features: ["map_base": true])
    try Data(written.utf8).write(to: folder.appending(path: "state.json"))
    let later = files(hub, phone, at: folder)
    #expect(await later.baseMap() != nil)
    await later.update(features: ["map_base": true])
    #expect(await later.baseMap() != nil)
}

@Test func aBaseMapThatWasNoGoodWaitsADayWhateverIsStarted() async {
    let hub = Hub(), phone = Phone(), folder = room()
    defer { try? FileManager.default.removeItem(at: folder) }
    hub.base = bytes
    hub.sha = String(repeating: "0", count: 64)
    await files(hub, phone, at: folder).update(features: ["map_base": true])
    hub.asked = []
    phone.now += 3600
    await files(hub, phone, at: folder).update(features: ["map_base": true])
    #expect(hub.asked == ["info"])
    hub.asked = []
    phone.now += 86_400
    await files(hub, phone, at: folder).update(features: ["map_base": true])
    #expect(hub.asked.contains("base 0"))
}

@Test func aDroppedBaseMapIsGoneAndNotFetchedAgainForADay() async {
    let hub = Hub(), phone = Phone(), folder = room()
    defer { try? FileManager.default.removeItem(at: folder) }
    hub.base = bytes
    let kept = files(hub, phone, at: folder)
    await kept.update(features: ["map_base": true])
    await kept.dropBase()
    #expect(await kept.baseMap() == nil)
    hub.asked = []
    phone.now += 3600
    await files(hub, phone, at: folder).update(features: ["map_base": true])
    #expect(await files(hub, phone, at: folder).baseMap() == nil && !hub.asked.contains { $0.hasPrefix("base ") })
}

@Test func aPartOfAnOlderVersionIsRemoved() async {
    let hub = Hub(), phone = Phone(), folder = room()
    defer { try? FileManager.default.removeItem(at: folder) }
    hub.base = bytes
    hub.onPart = { phone.call = phone.now }
    await files(hub, phone, at: folder).update(features: ["map_base": true])
    let old = folder.appending(path: "base-\(hub.version).part")
    #expect(FileManager.default.fileExists(atPath: old.path))
    hub.onPart = nil
    hub.version = "00000000000000bb"
    phone.now += 60
    await files(hub, phone, at: folder).update(features: ["map_base": true])
    #expect(!FileManager.default.fileExists(atPath: old.path))
}

@Test func aBaseMapFarOverItsSizeIsNeverAskedFor() async {
    let hub = Hub(), phone = Phone(), folder = room()
    defer { try? FileManager.default.removeItem(at: folder) }
    hub.said = 60_000_001
    await files(hub, phone, at: folder).update(features: ["map_base": true])
    #expect(hub.asked == ["info"])
}

@Test func theOneFileIsNotTriedAgainAtEveryStart() async {
    let hub = Hub(), phone = Phone(), folder = room()
    defer { try? FileManager.default.removeItem(at: folder) }
    hub.tiles = [1: tile(x: 1)]
    hub.isAllDamaged = true
    hub.areTilesGone = true
    await files(hub, phone, at: folder).update(features: ["map_outlines": true])
    hub.asked = []
    await files(hub, phone, at: folder).update(features: ["map_outlines": true])
    #expect(hub.asked == ["index", "tile 1"])
}

private func many(_ count: Int, version: String) -> [Int: [String: Any]] {
    Dictionary(uniqueKeysWithValues: (1...count).map { ($0, tile(x: $0, version: version)) })
}

@Test func tilesAreWrittenDownAsTheyCome() async {
    let hub = Hub(), phone = Phone(), folder = room()
    defer { try? FileManager.default.removeItem(at: folder) }
    hub.chunk = 1_000_000
    hub.tiles = many(3, version: "v1")
    await files(hub, phone, at: folder).update(features: ["map_outlines": true])
    hub.tiles = many(3, version: "v2")
    hub.onTile = { if hub.asked.last == "tile 2" { phone.call = phone.now } }
    phone.now += 86_400
    await files(hub, phone, at: folder).update(features: ["map_outlines": true])
    hub.onTile = nil
    hub.asked = []
    phone.now += 60
    await files(hub, phone, at: folder).update(features: ["map_outlines": true])
    #expect(hub.asked == ["index", "tile 3"])                  // (the first two were written down before the call)
}

@Test(arguments: [(30, true), (31, false)])
func manyChangedTilesWaitForWiFi(count: Int, overMobile: Bool) async {
    let hub = Hub(), phone = Phone(), folder = room()
    defer { try? FileManager.default.removeItem(at: folder) }
    hub.chunk = 1_000_000
    hub.tiles = many(count, version: "v1")
    let kept = files(hub, phone, at: folder)
    await kept.update(features: ["map_outlines": true])
    hub.tiles = many(count, version: "v2")
    hub.asked = []
    phone.now += 86_400
    phone.expensive = true
    await kept.update(features: ["map_outlines": true])
    #expect(hub.asked.count == (overMobile ? count + 1 : 1))
    hub.asked = []
    await kept.update(features: ["map_outlines": true])
    #expect(hub.asked.isEmpty)
    phone.expensive = false
    await kept.update(features: ["map_outlines": true])
    #expect(hub.asked.count == (overMobile ? 0 : count + 1))
}

@Test func aFullDiskOrAnAnswerThatCantBeReadIsNotTriedAtOnce() async throws {
    let hub = Hub(), phone = Phone(), folder = room()
    defer { try? FileManager.default.removeItem(at: folder) }
    hub.tiles = [1: tile(x: 1)]
    hub.isAllDamaged = true
    // (nothing can be written where the tile goes)
    try FileManager.default.createDirectory(at: folder.appending(path: "tile-1-14525.z/x"), withIntermediateDirectories: true)
    let kept = files(hub, phone, at: folder)
    for (after, asks) in [(0.0, true), (599, false), (1, true), (1199, false), (1, true)] {
        phone.now += after
        hub.asked = []
        await kept.update(features: ["map_outlines": true])
        #expect(hub.asked.isEmpty != asks)
    }
}

private let call = Point(latitude: 19.9965, longitude: 10.0)

@Test func aCallsOutlinesAreFetchedAtOnceAndOnlyWhatItNamesIsLit() async throws {
    let hub = Hub(), phone = Phone(), folder = room()
    defer { try? FileManager.default.removeItem(at: folder) }
    var two = tile()
    let first = (two["buildings"] as! [[String: Any]])[0]
    two["buildings"] = [first, first.merging(["id": "buildings/1002", "p": [[100, 100, 100, 0, 0, 100, -100, 0]]]) { $1 }]
    hub.tiles = [17294: two]
    phone.call = begin                                           // (a call has just come: the daily files wait, this doesn't)
    let files = files(hub, phone, at: folder)
    await files.update(features: both)
    #expect(hub.asked.isEmpty)
    await files.fetch(around: MapArea(around: call))
    #expect(hub.asked.contains("tile 17294") && !hub.asked.contains { $0.hasPrefix("index") || $0.hasPrefix("base") || $0.hasPrefix("all") },
            "\(hub.asked)")
    let shapes = await files.shapes(in: MapArea(around: call))
    let outlines = MapOutlines(shapes: shapes, callBuildings: ["buildings/1002"], credit: "")
    let second = shapes.filter { $0.id == "buildings/1002" }.map(\.rings)
    // (every part of that one, and no part of the building beside it)
    #expect(!second.isEmpty && MapOutline.lit(outlines) == second)
    #expect(MapOutline.lit(MapOutlines(shapes: shapes, callBuildings: [], credit: "")).isEmpty)
    // (what is here isn't asked for again)
    let asked = hub.asked.filter { $0 == "tile 17294" }.count
    await files.fetch(around: MapArea(around: call))
    #expect(asked > 0 && hub.asked.filter { $0 == "tile 17294" }.count == asked)
}

@Test func inLowDataModeACallsOutlinesAreNotFetched() async {
    let hub = Hub(), phone = Phone(), folder = room()
    defer { try? FileManager.default.removeItem(at: folder) }
    hub.tiles = [17294: tile()]
    phone.constrained = true
    await files(hub, phone, at: folder).fetch(around: MapArea(around: call))
    #expect(hub.asked.isEmpty)
}
