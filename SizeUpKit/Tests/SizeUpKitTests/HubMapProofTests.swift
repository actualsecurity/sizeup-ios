import Foundation
import Testing
@testable import SizeUpKit

/// Against the hub's own code on this machine (Tools/map-proof.sh). Without it, skipped.
private let address = ProcessInfo.processInfo.environment["SIZEUP_MAP_PROOF"].flatMap(URL.init(string:))

private func failure<T>(isolation: isolated (any Actor)? = #isolation, _ body: () async throws -> T) async -> HubFailure? {
    do {
        _ = try await body()
        return nil
    } catch { return error as? HubFailure }
}

@MainActor @Suite(.serialized, .enabled(if: address != nil)) struct HubMapProofTests {
    private let folder = URL.temporaryDirectory.appending(path: "map-proof-\(UUID().uuidString)")

    private func client(_ token: String = "dev-local") -> HubClient { HubClient(hub: address!, credential: FixedToken(token)) }

    private func say(_ what: [String: Any]) throws {
        let home = try #require(ProcessInfo.processInfo.environment["SIZEUP_MAP_PROOF_HOME"])
        try JSONSerialization.data(withJSONObject: what).write(to: URL(filePath: home).appending(path: "control.json"), options: .atomic)
    }

    private let all = ["reads": true, "site_info": true, "map_objects": true, "map_outlines": true, "map_base": true]

    /// The answer, once it is made (outlines and sites are built off the request).
    private func ready(_ ask: () async throws(HubFailure) -> MapReply) async throws -> (Data, String?) {
        for _ in 0..<100 {
            if case .new(let data, let etag) = try await ask() { return (data, etag) }
            try await Task.sleep(for: .milliseconds(300))
        }
        throw HubFailure.busy
    }

    @Test func theObjects() async throws {
        try say(["features": all])
        let source = client().map
        let features = try await client().features()
        #expect(features["map_objects"] == true && features["map_outlines"] == true)
        for what in MapRead.allCases {
            let (data, etag) = try await ready { () async throws(HubFailure) in try await source.read(what, etag: nil) }
            #expect(etag != nil, "no ETag for \(what.rawValue)")
            guard case .unchanged = try await source.read(what, etag: etag) else {
                Issue.record("\(what.rawValue): no 304")
                continue
            }
            switch what {
            case .hydrants:
                let read = try MapHydrants(json: data)
                print("PROOF hydrants \(read.hydrants.map { "\($0.number):\($0.status):\($0.grade)" }) credit '\(read.credit)'")
                #expect(read.hydrants.count == 5)
                #expect(read.hydrants.filter { $0.status.hasNoWater }.count == 2)
            case .firehouses:
                let read = try MapStations(json: data)
                print("PROOF firehouses \(read.stations.map { "\($0.house.id) \($0.short) units \($0.units)" })")
                #expect(read.stations.count == 1)
            case .sites:
                let read = try MapSites(json: data)
                print("PROOF sites \(read.sites.map { "building \($0.building ?? "-")" })")
                #expect(!read.sites.isEmpty)
            case .roads:
                let shown = try MapRoads(json: data).shown(at: .now)
                let closures = shown.drawn.map(MapClosure.init)
                print("PROOF drawn \(shown.drawn.map { "\($0.id) closed=\($0.isClosed) lines=\(MapClosure($0).lines.count) sign=\(MapClosure($0).signAt != nil)" })")
                print("PROOF alsoClosed \(shown.alsoClosed.map(\.id)) alsoAffected \(shown.alsoAffected.map(\.id))")
                print("PROOF notices \(shown.notices.map(\.title)) unplaced \(shown.unplacedNotices.map(\.title))")
                print("PROOF warning \(shown.warning ?? "-") coverage \(shown.coverage ?? "-") sources \(shown.sources.map { "\($0.name) current=\($0.isCurrent)" })")
                #expect(Set(shown.drawn.map(\.id)) == Set(["line", "lines", "area", "areas", "point", "open"].map { "wzdx:\($0)" }))
                #expect(shown.alsoClosed.map(\.id) == ["wzdx:nowhere"] && shown.alsoAffected.map(\.id) == ["wzdx:slow"])
                #expect(closures.allSatisfy { $0.signAt != nil })
                #expect(shown.notices.count == 1 && shown.unplacedNotices.count == 1)
            }
        }
    }

    @Test func theBaseMap() async throws {
        try say(["features": all])
        let source = client().map
        let files = MapFiles(folder: folder, source: source,
                             conditions: { MapFetchConditions(isExpensive: false, isLowPower: false, callCameAt: nil) })
        defer { try? FileManager.default.removeItem(at: folder) }
        await files.update(features: ["map_base": true])
        let file = try #require(await files.baseMap())
        let size = try Data(contentsOf: file).count
        print("PROOF base \(file.lastPathComponent) \(size) bytes")
        #expect(size == 1_500_000)
        let version = String(file.deletingPathExtension().lastPathComponent.dropFirst("base-".count))
        guard case .part(let part) = try await source.part(of: .base(version: version), from: 100, count: 10, ifRange: "\"\(version)\"") else {
            Issue.record("no part")
            return
        }
        #expect(part.start == 100 && part.data.count == 10 && part.total == size && part.etag == "\"\(version)\"")
        guard case .part(let whole) = try await source.part(of: .base(version: version), from: 100, count: 10, ifRange: "\"other\"") else { return }
        #expect(whole.start == 0 && whole.data.count == size)
        let past = await failure { try await source.part(of: .base(version: version), from: size + 1, count: 1, ifRange: nil) }
        let gone = await failure { try await source.part(of: .base(version: String(repeating: "0", count: 16)), from: 0, count: 1, ifRange: nil) }
        #expect(past == .unexpected && gone == .notServed)
        try say(["features": ["reads": true]])
        let off = await failure { try await source.baseMapInfo() }
        #expect(off == .notServed)
        try say(["features": all])
    }

    @Test func theOutlines() async throws {
        try say(["features": all])
        let source = client().map
        var index: (Data, String?)?
        for _ in 0..<100 where index == nil {
            switch try await source.outlineIndex(etag: nil) {
            case .new(let data, let etag): index = (data, etag)
            default: try await Task.sleep(for: .milliseconds(300))
            }
        }
        let (data, tag) = try #require(index)
        guard case .unchanged = try await source.outlineIndex(etag: tag) else { Issue.record("index: no 304"); return }
        print("PROOF index \(String(decoding: data, as: UTF8.self))")

        // the whole file in small pieces, taken up again by its mark
        var whole = Data(), mark: String?
        while true {
            guard case .part(let part) = try await source.part(of: .allOutlines, from: whole.count, count: 200, ifRange: mark) else {
                Issue.record("no part")
                return
            }
            #expect(part.start == whole.count)
            whole += part.data
            mark = part.etag
            if whole.count >= part.total { break }
        }
        #expect(mark != nil)
        let plain = try #require(inflated(whole, window: 31, limit: MapFiles.allUnpackedMax))
        #expect((try JSONSerialization.jsonObject(with: plain) as? [String: Any])?["tiles"] != nil)
        let past = await failure { try await source.part(of: .allOutlines, from: whole.count + 10, count: 10, ifRange: mark) }
        #expect(past == .unexpected)
        guard case .part(let again) = try await source.part(of: .allOutlines, from: 100, count: 10, ifRange: "\"other\"") else { return }
        #expect(again.start == 0 && again.data.count == again.total, "another file's mark: the whole is sent")

        let files = MapFiles(folder: folder, source: source, conditions: { MapFetchConditions(isExpensive: false, isLowPower: false, callCameAt: nil) })
        defer { try? FileManager.default.removeItem(at: folder) }
        await files.update(features: all)
        let everywhere = MapArea(south: -90, west: -180, north: 90, east: 180)
        let first = await files.shapes(in: everywhere)
        let credit = await files.outlineCredit()
        let tally = Dictionary(grouping: first, by: \.kind).mapValues(\.count)
        print("PROOF shapes \(tally) credit '\(credit)' numbers \(first.flatMap(\.numbers).map(\.label).sorted()) parts \(first.filter { $0.id == "buildings/900001" }.count)")
        #expect(tally[.building] ?? 0 > 3 && tally[.driveway] == 1 && tally[.parking] == 1 && tally[.wall] == 1)
        #expect(first.filter { $0.id == "buildings/900001" }.count == 2, "a building of two parts")
        #expect(first.contains { $0.id == "buildings/900002" })

        // the data moves on: a tile goes, another comes; the phone asks again another day
        try say(["features": all, "change": 1])
        var after: [OutlineShape] = first
        for _ in 0..<15 where !after.contains(where: { $0.id == "buildings/900003" }) {
            try await Task.sleep(for: .seconds(2))
            // (as the app does at its next start: each is looked at anew)
            let later = MapFiles(folder: folder, source: source, conditions: { MapFetchConditions(isExpensive: false, isLowPower: false, callCameAt: nil) })
            await later.update(features: all)
            after = await later.shapes(in: everywhere)
        }
        if case .new(let moved, _) = try await source.outlineIndex(etag: nil) { print("PROOF index after \(String(decoding: moved, as: UTF8.self))") }
        print("PROOF kept after \(after.map(\.id).filter { $0.hasPrefix("buildings/9") })")
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] { print("PROOF file \(name)") }
        #expect(after.contains { $0.id == "buildings/900003" } && !after.contains { $0.id == "buildings/900002" })
    }

    /// A call's map: the hub's word on which building is the call's, and that outline fetched around the call.
    @Test func theCallsBuilding() async throws {
        try say(["features": all])
        var found: (Point, [String])?
        for id in 1...9 {
            for _ in 0..<20 {
                guard let call = try? await client().sizeUp("\(id)"), let point = call.point,
                      let around = try? await client().surroundings("\(id)") else { break }
                print("PROOF call \(id) buildings \(String(describing: around.buildings))")
                if let buildings = around.buildings, !buildings.isEmpty { found = (point, buildings) }
                if around.buildings != nil { break }
                try await Task.sleep(for: .milliseconds(500))
            }
        }
        let (point, buildings) = try #require(found)
        let files = MapFiles(folder: folder, source: client().map,
                             conditions: { MapFetchConditions(isExpensive: false, isLowPower: false, callCameAt: .now) })
        defer { try? FileManager.default.removeItem(at: folder) }
        var shapes: [OutlineShape] = []
        for _ in 0..<15 where shapes.isEmpty {
            await files.fetch(around: MapArea(around: point))
            shapes = await files.shapes(in: MapArea(around: point))
            if shapes.isEmpty { try await Task.sleep(for: .seconds(1)) }
        }
        let lit = MapOutline.lit(MapOutlines(shapes: shapes, callBuildings: buildings, credit: ""))
        print("PROOF lit \(lit.count) of \(shapes.filter { $0.kind == .building }.count) buildings for \(buildings)")
        #expect(!lit.isEmpty)
    }

    @Test func aRefusedPhoneASwitchOffAndNothingThere() async throws {
        try say(["features": all])
        // (a fixed token can't renew after a 401, so the app is not told why here; its own sign-in asks. A 403 says so.)
        for (token, expected) in [("dev-revoked", HubFailure.signInNeeded), ("dev-inactive", .signInNeeded), ("nobody", .signInNeeded), ("dev-gone", .accountInactive)] {
            let refused = await failure { try await client(token).map.read(.hydrants, etag: nil) }
            print("PROOF \(token): \(String(describing: refused))")
            #expect(refused == expected)
        }
        try say(["features": ["reads": true]])
        for what in MapRead.allCases {
            let off = await failure { try await client().map.read(what, etag: nil) }
            #expect(off == .notServed, "\(what.rawValue)")
        }
        let outlines = await failure { try await client().map.outlineIndex(etag: nil) }
        let tile = await failure { try await client().map.outlineTile(x: 1, y: 1) }
        #expect(outlines == .notServed && tile == .notServed)
        let off = try await client().features()
        #expect(off["map_objects"] != true)
        try say(["features": all])
        let none = await failure { try await client().map.outlineTile(x: 1, y: 1) }
        #expect(none == .notServed)
        let data = MapData(objects: MapObjects(source: client().map, folder: nil), files: nil, features: { try await client().features() })
        await data.step()
        await data.step()
        #expect(data.objects.hydrants != nil && data.objects.roads != nil && data.objects.firehouses != nil)
    }
}
