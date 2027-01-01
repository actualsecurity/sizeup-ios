import CryptoKit
import Foundation

public extension Notification.Name {
    /// The base map or the outlines on the phone changed. Posted off the main thread.
    static let mapDataChanged = Notification.Name("sizeup.mapDataChanged")
}

public enum MapDownload: Hashable, Sendable { case base(version: String), allOutlines }

public enum MapAnswer: Sendable {
    case unchanged
    case new(Data, etag: String?)
    /// 429 or 503: `Retry-After`, when it was said.
    case later(after: TimeInterval?)
}

public struct MapPart: Sendable {
    public let data: Data
    /// Where these bytes go. 0 when the whole file was sent after all (it isn't the one the first part came from).
    public let start, total: Int
    public let etag: String?
    public init(data: Data, start: Int, total: Int, etag: String?) {
        (self.data, self.start, self.total, self.etag) = (data, start, total, etag)
    }
}

public enum MapPartAnswer: Sendable {
    case part(MapPart)
    case later(after: TimeInterval?)
}

/// The hub's side, made from the generated client once the specs are on the hub's main. Its requests are to be of low
/// priority. A 404 throws `notServed`; a 416 `unexpected`.
public protocol MapFileSource: Sendable {
    func baseMapInfo() async throws(HubFailure) -> MapAnswer
    func outlineIndex(etag: String?) async throws(HubFailure) -> MapAnswer
    func outlineTile(x: Int, y: Int) async throws(HubFailure) -> MapAnswer
    /// Up to `count` bytes from `start` (`Range`, with `If-Range` when `ifRange` is given).
    func part(of what: MapDownload, from start: Int, count: Int, ifRange: String?) async throws(HubFailure) -> MapPartAnswer
}

/// What the phone is doing, as far as fetching map files goes.
public struct MapFetchConditions: Sendable {
    /// Mobile data, or another the phone calls expensive.
    public var isExpensive, isLowPower: Bool
    /// Low Data Mode: no file at all.
    public var isConstrained: Bool
    /// When the newest call came in.
    public var callCameAt: Date?
    public init(isExpensive: Bool, isLowPower: Bool, callCameAt: Date?, isConstrained: Bool = false) {
        (self.isExpensive, self.isLowPower, self.callCameAt) = (isExpensive, isLowPower, callCameAt)
        self.isConstrained = isConstrained
    }
}

/// The map files kept on the phone: the base map (`map_base`) and the outlines (`map_outlines`). One folder, out of the
/// backup and unreadable before the first unlock. Everything here runs off the main thread.
public actor MapFiles {
    /// Every field is read by itself, so a state of another version of the app never hides what is on disk.
    private struct State: Codable {
        var base: String?
        var tiles: [String: Tile] = [:]
        var indexETag: String?
        var credit = ""
        var partials: [String: Partial] = [:]
        /// A base map that was no good, and the outlines' one file while it is tried: not again for a day, not even
        /// after the app was ended in the middle of it.
        var failedBase: Failed?
        var allTried: Date?

        init() {}

        init(from decoder: Decoder) throws {
            let said = try decoder.container(keyedBy: CodingKeys.self)
            func read<Value: Decodable>(_ key: CodingKeys) -> Value? { try? said.decode(Value.self, forKey: key) }
            base = read(.base)
            tiles = read(.tiles) ?? [:]
            indexETag = read(.indexETag)
            credit = read(.credit) ?? ""
            partials = read(.partials) ?? [:]
            failedBase = read(.failedBase)
            allTried = read(.allTried)
        }
    }
    private struct Failed: Codable {
        var version: String
        var at: Date
    }
    private struct Tile: Codable {
        var version: String
        /// [west, south, east, north]
        var box: [Double]
    }
    private struct Partial: Codable {
        var etag: String?
        var total: Int
    }
    private struct BaseInfo: Decodable { let version: String; let bytes: Int; let sha256: String }
    private struct Index: Decodable {
        let z: Int, format: String, credit: String
        let tiles: [Entry]
        struct Entry: Decodable { let x, y: Int; let version: String; let bbox: [Double] }
    }
    private enum Stop: Error { case stop }
    /// What came is not a file this could be.
    private struct Broken: Error {}

    static let chunk = 512 * 1024
    private static let allPart = "outlines-all.part"
    /// Some times what they are now (7 to 10 MB the base map; 3.6 MB the outlines, 10 MB unpacked).
    static let baseMax = 60_000_000, allMax = 16_000_000, allUnpackedMax = 48_000_000, tileMax = 4_000_000
    /// A first base map larger than this waits for Wi-Fi; a newer one of any size does.
    static let baseOverMobile = 15_000_000
    /// More changed tiles than this wait for Wi-Fi.
    static let tilesOverMobile = 30
    /// More tiles than this in view: too far out for outlines to be seen.
    static let viewMax = 64

    private let folder: URL
    private let source: any MapFileSource
    private let conditions: @Sendable () async -> MapFetchConditions
    private let now: @Sendable () -> Date
    private var state: State?
    private var checked: [String: Date] = [:]
    /// After a full disk or an answer that can't be read: 10 minutes, doubling to a day.
    private var holdOff: [String: (until: Date, wait: TimeInterval)] = [:]
    private var waitsForWiFi = false
    private var notBefore = Date.distantPast
    private var isRunning = false
    private var isChanged = false
    /// Moves on when everything is dropped: what was under way then writes nothing.
    private var generation = 0
    private var decoded: [String: [OutlineShape]] = [:]

    public init(folder: URL, source: any MapFileSource, conditions: @escaping @Sendable () async -> MapFetchConditions,
                now: @escaping @Sendable () -> Date = { Date() }) {
        (self.folder, self.source, self.conditions, self.now) = (folder, source, conditions, now)
    }

    // MARK: - What the map reads

    /// A whole PMTiles file, its name new for each version; nil while there is none.
    public func baseMap() -> URL? {
        guard let version = load()?.base else { return nil }
        let file = baseFile(version)
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    /// The kept base map drew nothing where it should: it goes, and that version is not fetched again for a day.
    public func dropBase() {
        guard let version = load()?.base else { return }
        try? FileManager.default.removeItem(at: baseFile(version))
        try? commit {
            $0.base = nil
            $0.failedBase = Failed(version: version, at: now())
        }
    }

    public func outlineCredit() -> String { load()?.credit ?? "" }

    public func shapes(south: Double, west: Double, north: Double, east: Double) -> [OutlineShape] {
        guard let state = load() else { return [] }
        let keys = state.tiles.filter { _, tile in
            tile.box.count == 4 && tile.box[0] <= east && tile.box[2] >= west && tile.box[1] <= north && tile.box[3] >= south
        }.keys.sorted()
        guard keys.count <= Self.viewMax else { return [] }
        if decoded.count + keys.count > 2 * Self.viewMax { decoded = [:] }
        return keys.flatMap { key -> [OutlineShape] in
            if let shapes = decoded[key] { return shapes }
            // (not there to be read is not the same as damaged)
            guard let packed = try? Data(contentsOf: tileFile(key)) else { return [] }
            guard let plain = inflated(packed, window: -15, limit: Self.tileMax), let shapes = OutlineReader.shapes(plain) else {
                drop(tile: key)
                return []
            }
            decoded[key] = shapes
            return shapes
        }
    }

    // MARK: - Fetching

    /// A call's map is open: the outlines around it that aren't here yet, at once and tile by tile. They wait for no
    /// other map file, nor for the quiet after a call. In Low Data Mode nothing is fetched.
    public func fetch(around area: MapArea) async {
        guard now() >= notBefore, load() != nil else { return }
        let started = generation
        prepare()
        for (x, y) in Self.tiles(area) where state?.tiles["\(x)-\(y)"] == nil {
            let current = await conditions()
            guard generation == started, !Task.isCancelled, !current.isConstrained else { break }
            let reply: MapAnswer
            do { reply = try await source.outlineTile(x: x, y: y) } catch HubFailure.notServed { continue } catch { break }
            guard generation == started else { return }
            guard case .new(let tile, _) = reply else {
                _ = put(off: reply)
                break
            }
            guard tile.count <= Self.tileMax, let object = try? JSONSerialization.jsonObject(with: tile) as? [String: Any],
                  let version = object["version"] as? String, OutlineReader.shapes(object: object) != nil else { continue }
            do {
                try keep(tile, key: "\(x)-\(y)", version: version, box: Self.box(x: x, y: y))
                try commit { _ in }
            } catch { break }
        }
        if isChanged, generation == started { changed() }
    }

    /// The zoom 15 tiles this area touches; none when it is far too wide to be a call's surroundings.
    private static func tiles(_ area: MapArea) -> [(Int, Int)] {
        func column(_ longitude: Double) -> Int { min(32_767, max(0, Int((longitude + 180) / 360 * 32_768))) }
        func row(_ latitude: Double) -> Int {
            min(32_767, max(0, Int((1 - asinh(tan(latitude * .pi / 180)) / .pi) / 2 * 32_768)))
        }
        let columns = column(area.west)...column(area.east), rows = row(area.north)...row(area.south)
        guard columns.count * rows.count <= 9 else { return [] }
        return columns.flatMap { x in rows.map { (x, $0) } }
    }

    /// West, south, east, north, as the index has them.
    private static func box(x: Int, y: Int) -> [Double] {
        func longitude(_ x: Int) -> Double { Double(x) / 32_768 * 360 - 180 }
        func latitude(_ y: Int) -> Double { atan(sinh(.pi * (1 - 2 * Double(y) / 32_768))) * 180 / .pi }
        return [longitude(x), latitude(y + 1), longitude(x + 1), latitude(y)]
    }

    /// Ask at app start and now and then (and when the network changes): each file is looked at once a day, and what was
    /// put off goes on where it was.
    public func update(features: [String: Bool]) async {
        guard !isRunning, now() >= notBefore, load() != nil else { return }
        isRunning = true
        defer {
            isRunning = false
            if isChanged { changed() }
        }
        prepare()
        sweep()
        let started = generation
        do {
            if features["map_base"] == true { try await turn("base", started, updateBase) }
            if features["map_outlines"] == true { try await turn("outlines", started, updateOutlines) }
        } catch HubFailure.signInNeeded, HubFailure.accountInactive {
            forget()
        } catch {}
    }

    /// Signed out, or the hub refuses this phone: nothing is left.
    public func forget() {
        generation += 1
        try? FileManager.default.removeItem(at: folder)
        (state, checked, decoded, notBefore) = (nil, [:], [:], .distantPast)
        (holdOff, waitsForWiFi) = ([:], false)
        isChanged = false
        changed()
    }

    /// One file's turn, once a day. `body` says whether it got to the end; a failure of its own leaves the other's turn.
    private func turn(_ name: String, _ started: Int, _ body: (Int) async throws -> Bool) async throws {
        if let at = checked[name], now().timeIntervalSince(at) < 86_400 { return }
        if let held = holdOff[name], now() < held.until { return }
        do {
            if try await body(started) {
                checked[name] = now()
                holdOff[name] = nil
            }
        } catch let failure as HubFailure {
            switch failure {
            case .signInNeeded, .accountInactive: throw failure
            case .notServed: checked[name] = now()             // (there is none: what is here stays)
            case .unexpected: backOff(name)
            default: break                                     // (no network, or busy: the next time)
            }
        } catch is Stop {
        } catch is CancellationError {
        } catch {
            backOff(name)
        }
    }

    private func backOff(_ name: String) {
        let wait = min(86_400, holdOff[name].map { $0.wait * 2 } ?? 600)
        holdOff[name] = (now().addingTimeInterval(wait), wait)
    }

    private func updateBase(_ started: Int) async throws -> Bool {
        try await allowed(started, overMobile: true)           // (the question is a few bytes)
        let answer = try await source.baseMapInfo()
        try still(started)
        guard case .new(let data, _) = answer else { return put(off: answer) }
        let info = try JSONDecoder().decode(BaseInfo.self, from: data)
        guard info.version.count == 16, info.version.allSatisfy(\.isHexDigit), info.bytes > 0, info.bytes <= Self.baseMax else { return true }
        let have = baseMap()
        let isHere = info.version == state?.base && have != nil
        let partial = folder.appending(path: "base-\(info.version).part")
        // (parts of versions no longer wanted)
        for name in names() where name.hasPrefix("base-") && name.hasSuffix(".part") && (isHere || name != partial.lastPathComponent) {
            discard(folder.appending(path: name))
        }
        if isHere { return true }
        if let failed = state?.failedBase, failed.version == info.version, now().timeIntervalSince(failed.at) < 86_400 { return true }
        let failed = Failed(version: info.version, at: now())
        do {
            guard try await download(.base(version: info.version), to: partial, limit: Self.baseMax, overMobile: have == nil && info.bytes <= Self.baseOverMobile, started)
            else { return false }
        } catch HubFailure.notServed {                         // (there is a newer one by now: ask again next time)
            discard(partial)
            return false
        } catch is Broken {
            try commit { $0.failedBase = failed }
            return true
        }
        try commit { $0.failedBase = failed }                  // (tried, before it is read)
        guard Self.size(partial) == info.bytes, Self.sha256(partial) == info.sha256 else {
            discard(partial)
            return true
        }
        let file = baseFile(info.version)
        try? FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: partial, to: file)    // a rename: whole, or not there
        // (not written down, not moved on: the map there was stays the one)
        try commit {
            $0.base = info.version
            $0.partials[partial.lastPathComponent] = nil
            $0.failedBase = nil
        }
        isChanged = true
        return true
    }

    private func updateOutlines(_ started: Int) async throws -> Bool {
        if waitsForWiFi, await conditions().isExpensive { return false }
        try await allowed(started, overMobile: true)
        let answer = try await source.outlineIndex(etag: state?.indexETag)
        try still(started)
        if case .unchanged = answer { return true }
        guard case .new(let data, let etag) = answer else { return put(off: answer) }
        let index = try JSONDecoder().decode(Index.self, from: data)
        // (an empty list, a hub with no such data: what is here stays)
        guard index.z == 15, index.format == OutlineReader.format, !index.tiles.isEmpty, index.tiles.count <= 20_000 else { return true }
        let listed = Dictionary(index.tiles.filter { (0..<32_768).contains($0.x) && (0..<32_768).contains($0.y) }
            .map { ("\($0.x)-\($0.y)", $0) }) { first, _ in first }
        try commit { $0.credit = index.credit }
        let isAllDue = state?.tiles.isEmpty == true && state?.allTried.map { now().timeIntervalSince($0) >= 86_400 } != false
        if isAllDue {
            guard try await takeAll(listed, started) else { return false }
        } else {
            discard(folder.appending(path: Self.allPart))
        }
        let stale = listed.sorted { $0.key < $1.key }.filter { state?.tiles[$0.key]?.version != $0.value.version }
        let isMany = stale.count > Self.tilesOverMobile
        waitsForWiFi = false
        var isWhole = true
        for (key, entry) in stale {
            do { try await allowed(started, overMobile: !isMany) } catch {
                waitsForWiFi = isMany
                throw error
            }
            let reply: MapAnswer
            do { reply = try await source.outlineTile(x: entry.x, y: entry.y) } catch HubFailure.notServed {
                isWhole = false
                continue
            }
            try still(started)
            guard case .new(let tile, _) = reply else { return put(off: reply) }
            guard tile.count <= Self.tileMax, let object = try? JSONSerialization.jsonObject(with: tile) as? [String: Any],
                  let version = object["version"] as? String, OutlineReader.shapes(object: object) != nil else {
                isWhole = false
                continue
            }
            try keep(tile, key: key, version: version, box: entry.bbox)
            try commit { _ in }                                // (as it goes: an app ended here asks for the rest only)
        }
        for key in state?.tiles.keys.filter({ listed[$0] == nil }) ?? [] { drop(tile: key) }
        try commit { $0.indexETag = isWhole ? etag : nil }
        return true
    }

    /// The first copy: every tile in one gzip file.
    private func takeAll(_ listed: [String: Index.Entry], _ started: Int) async throws -> Bool {
        let partial = folder.appending(path: Self.allPart)
        do {
            guard try await download(.allOutlines, to: partial, limit: Self.allMax, overMobile: true, started) else { return false }
        } catch is Broken {
            try commit { $0.allTried = now() }
            return true
        }
        try commit { $0.allTried = now() }                     // (tried, before it is read)
        defer { discard(partial) }
        guard let packed = try? Data(contentsOf: partial), let plain = inflated(packed, window: 31, limit: Self.allUnpackedMax),
              let whole = try? JSONSerialization.jsonObject(with: plain) as? [String: Any], let tiles = whole["tiles"] as? [[String: Any]]
        else { return true }                                   // (damaged: the tiles are then read one by one)
        for tile in tiles {
            guard let x = tile["x"] as? Int, let y = tile["y"] as? Int, let version = tile["version"] as? String,
                  let entry = listed["\(x)-\(y)"], OutlineReader.shapes(object: tile) != nil,
                  let alone = try? JSONSerialization.data(withJSONObject: tile), alone.count <= Self.tileMax else { continue }
            try keep(alone, key: "\(x)-\(y)", version: version, box: entry.bbox)
        }
        try commit { $0.allTried = nil }
        return true
    }

    /// A file in pieces, going on from what is already here. True when all of it is.
    private func download(_ what: MapDownload, to file: URL, limit: Int, overMobile: Bool, _ started: Int) async throws -> Bool {
        let name = file.lastPathComponent
        while true {
            var have = Self.size(file) ?? 0
            let known = state?.partials[name]
            if have > 0, let known, have >= known.total { return true }
            try await allowed(started, overMobile: overMobile)
            let answer: MapPartAnswer
            do { answer = try await source.part(of: what, from: have, count: Self.chunk, ifRange: have > 0 ? known?.etag : nil) }
            catch HubFailure.unexpected {
                discard(file)
                throw HubFailure.unexpected
            }
            try still(started)
            guard case .part(let part) = answer else {
                if case .later(let after) = answer { wait(after) }
                return false
            }
            if part.start == 0, have > 0 {
                discard(file)
                have = 0
            }
            guard part.start == have, !part.data.isEmpty, part.total <= limit, part.data.count <= part.total - have else {
                discard(file)
                throw Broken()
            }
            try append(part.data, to: file)
            try commit { $0.partials[name] = Partial(etag: part.etag, total: part.total) }
            if have + part.data.count >= part.total { return true }
        }
    }

    private func allowed(_ started: Int, overMobile: Bool) async throws {
        let now = now(), current = await conditions()
        try still(started)
        if current.isLowPower || current.isConstrained || (current.isExpensive && !overMobile) { throw Stop.stop }
        if let call = current.callCameAt, now.timeIntervalSince(call) < 60 { throw Stop.stop }
    }

    private func still(_ started: Int) throws {
        if generation != started || Task.isCancelled { throw Stop.stop }
    }

    private func put(off answer: MapAnswer) -> Bool {
        if case .later(let after) = answer { wait(after) }
        return false
    }

    private func wait(_ after: TimeInterval?) { notBefore = now().addingTimeInterval(min(60, max(1, after ?? 10))) }

    // MARK: - The folder

    private func baseFile(_ version: String) -> URL { folder.appending(path: "base-\(version).pmtiles") }
    private func tileFile(_ key: String) -> URL { folder.appending(path: "tile-\(key).z") }
    private var stateFile: KeptFile<State> { KeptFile(folder.appending(path: "state.json")) }

    /// Nil while it can't be read (before the first unlock): then nothing is done, so nothing is written over.
    private func load() -> State? {
        if let state { return state }
        var read: State
        do { read = try stateFile.read() ?? State() } catch { return nil }
        // A state that is lost or says nothing must not hide a good map: the one that is there is taken up.
        if read.base.map({ !FileManager.default.fileExists(atPath: baseFile($0).path) }) != false, let found = wholeMapOnDisk() {
            read.base = found
            try? stateFile.write(read)
        }
        state = read
        return state
    }

    private func wholeMapOnDisk() -> String? {
        names().filter { $0.hasPrefix("base-") && $0.hasSuffix(".pmtiles") }
            .filter { Self.isWholeMap(folder.appending(path: $0)) }
            .max { Self.date(folder.appending(path: $0)) < Self.date(folder.appending(path: $1)) }
            .map { String($0.dropFirst("base-".count).dropLast(".pmtiles".count)) }
    }

    /// A PMTiles file with its header, and every part the header names inside it.
    private static func isWholeMap(_ file: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 127), header.count == 127, let size = try? handle.seekToEnd() else { return false }
        let bytes = [UInt8](header)
        guard bytes[0..<7].elementsEqual("PMTiles".utf8), bytes[7] == 3 else { return false }
        func number(_ at: Int) -> UInt64 { (0..<8).reduce(0) { $0 | UInt64(bytes[at + $1]) << (8 * $1) } }
        return [8, 24, 40, 56].allSatisfy { at in
            let (end, isTooFar) = number(at).addingReportingOverflow(number(at + 8))
            return !isTooFar && end <= size
        }
    }

    private static func date(_ file: URL) -> Date {
        (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date ?? .distantPast
    }

    private func names() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] }

    /// The state moves on only once it is written.
    private func commit(_ change: (inout State) -> Void) throws {
        guard var next = state else { throw Stop.stop }
        change(&next)
        try stateFile.write(next)
        state = next
    }

    private func prepare() {
        var attributes: [FileAttributeKey: Any] = [:]
        #if os(iOS)
        attributes[.protectionKey] = FileProtectionType.completeUntilFirstUserAuthentication
        #endif
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: attributes)
        var url = folder, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    /// Older base maps go on the next round, not under the map's feet.
    private func sweep() {
        // (never while the current one isn't there: then another may be all there is)
        guard let current = state?.base, FileManager.default.fileExists(atPath: baseFile(current).path) else { return }
        for name in names()
        where name.hasPrefix("base-") && name.hasSuffix(".pmtiles") && name != baseFile(current).lastPathComponent {
            try? FileManager.default.removeItem(at: folder.appending(path: name))
        }
    }

    /// The file only; `commit` writes it down. Throws on a full disk.
    private func keep(_ tile: Data, key: String, version: String, box: [Double]) throws {
        let packed = try (tile as NSData).compressed(using: .zlib) as Data
        var options: Data.WritingOptions = [.atomic]
        #if os(iOS)
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        try packed.write(to: tileFile(key), options: options)
        state?.tiles[key] = Tile(version: version, box: box)
        decoded[key] = nil
        isChanged = true
    }

    /// Gone, and asked for again the next time.
    private func drop(tile key: String) {
        try? FileManager.default.removeItem(at: tileFile(key))
        state?.tiles[key] = nil                                // (gone from disk, whether or not that can be written)
        state?.indexETag = nil
        decoded[key] = nil
        checked["outlines"] = nil
        isChanged = true
        try? commit { _ in }
    }

    private func append(_ data: Data, to file: URL) throws {
        if !FileManager.default.fileExists(atPath: file.path) {
            var attributes: [FileAttributeKey: Any] = [:]
            #if os(iOS)
            attributes[.protectionKey] = FileProtectionType.completeUntilFirstUserAuthentication
            #endif
            guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: attributes) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }

    private func discard(_ file: URL) {
        try? FileManager.default.removeItem(at: file)
        if state?.partials[file.lastPathComponent] != nil { try? commit { $0.partials[file.lastPathComponent] = nil } }
    }

    private func changed() {
        isChanged = false
        NotificationCenter.default.post(name: .mapDataChanged, object: nil)
    }

    private static func size(_ file: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int
    }

    private static func sha256(_ file: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        var hash = SHA256()
        // (a pool each piece, so that the file is never all in memory)
        while autoreleasepool(invoking: {
            guard let data = try? handle.read(upToCount: 1 << 20), !data.isEmpty else { return false }
            hash.update(data: data)
            return true
        }) {}
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
