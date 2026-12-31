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
    /// When the newest call came in.
    public var callCameAt: Date?
    public init(isExpensive: Bool, isLowPower: Bool, callCameAt: Date?) {
        (self.isExpensive, self.isLowPower, self.callCameAt) = (isExpensive, isLowPower, callCameAt)
    }
}

/// The map files kept on the phone: the base map (`map_base`) and the outlines (`map_outlines`). One folder, out of the
/// backup and unreadable before the first unlock. Everything here runs off the main thread.
public actor MapFiles {
    private struct State: Codable {
        var base: String?
        var tiles: [String: Tile] = [:]
        var indexETag: String?
        var credit = ""
        var partials: [String: Partial] = [:]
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

    static let chunk = 512 * 1024
    private static let baseMax = 500_000_000, allMax = 64_000_000, allUnpackedMax = 256_000_000, tileMax = 4_000_000
    /// More tiles than this in view: too far out for outlines to be seen.
    static let viewMax = 64

    private let folder: URL
    private let source: any MapFileSource
    private let conditions: @Sendable () async -> MapFetchConditions
    private let now: @Sendable () -> Date
    private var state: State?
    private var checked: [String: Date] = [:]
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
        isChanged = false
        changed()
    }

    /// One file's turn, once a day. `body` says whether it got to the end; a failure of its own leaves the other's turn.
    private func turn(_ name: String, _ started: Int, _ body: (Int) async throws -> Bool) async throws {
        if let at = checked[name], now().timeIntervalSince(at) < 86_400 { return }
        do {
            if try await body(started) { checked[name] = now() }
        } catch let failure as HubFailure where failure == .signInNeeded || failure == .accountInactive {
            throw failure
        } catch HubFailure.notServed {
            checked[name] = now()                              // (there is none: what is here stays)
        } catch {}
    }

    private func updateBase(_ started: Int) async throws -> Bool {
        try await allowed(started, overMobile: true)           // (the question is a few bytes)
        let answer = try await source.baseMapInfo()
        try still(started)
        guard case .new(let data, _) = answer else { return put(off: answer) }
        let info = try JSONDecoder().decode(BaseInfo.self, from: data)
        guard info.version.count == 16, info.version.allSatisfy(\.isHexDigit), info.bytes > 0, info.bytes <= Self.baseMax else { return true }
        if info.version == state?.base, baseMap() != nil { return true }
        let partial = folder.appending(path: "base-\(info.version).part")
        // (a 404 here: there is a newer one by now, so ask again next time)
        do { guard try await download(.base(version: info.version), to: partial, limit: Self.baseMax, overMobile: baseMap() == nil, started)
             else { return false } }
        catch HubFailure.notServed {
            discard(partial)
            return false
        }
        guard Self.size(partial) == info.bytes, Self.sha256(partial) == info.sha256 else {
            discard(partial)
            return true                                        // (tried again tomorrow, not at once)
        }
        let file = baseFile(info.version)
        try? FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: partial, to: file)    // a rename: whole, or not there
        state?.base = info.version
        state?.partials[partial.lastPathComponent] = nil
        save()
        isChanged = true
        return true
    }

    private func updateOutlines(_ started: Int) async throws -> Bool {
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
        state?.credit = index.credit
        if state?.tiles.isEmpty == true {
            guard try await takeAll(listed, started) else { return false }
        }
        var isWhole = true
        for (key, entry) in listed.sorted(by: { $0.key < $1.key }) where state?.tiles[key]?.version != entry.version {
            try await allowed(started, overMobile: true)       // (only what changed: small)
            let reply: MapAnswer
            do { reply = try await source.outlineTile(x: entry.x, y: entry.y) } catch HubFailure.notServed {
                isWhole = false
                continue
            }
            try still(started)
            guard case .new(let tile, _) = reply else { return put(off: reply) }
            guard let object = try? JSONSerialization.jsonObject(with: tile) as? [String: Any],
                  let version = object["version"] as? String, OutlineReader.shapes(object: object) != nil,
                  keep(tile, key: key, version: version, box: entry.bbox) else {
                isWhole = false
                continue
            }
        }
        for key in state?.tiles.keys.filter({ listed[$0] == nil }) ?? [] { drop(tile: key) }
        state?.indexETag = isWhole ? etag : nil
        save()
        return true
    }

    /// The first copy: every tile in one gzip file.
    private func takeAll(_ listed: [String: Index.Entry], _ started: Int) async throws -> Bool {
        let partial = folder.appending(path: "outlines-all.part")
        guard try await download(.allOutlines, to: partial, limit: Self.allMax, overMobile: true, started) else { return false }
        defer { discard(partial) }
        guard let packed = try? Data(contentsOf: partial), let plain = inflated(packed, window: 31, limit: Self.allUnpackedMax),
              let whole = try? JSONSerialization.jsonObject(with: plain) as? [String: Any], let tiles = whole["tiles"] as? [[String: Any]]
        else { return true }                                   // (damaged: the tiles are then read one by one)
        for tile in tiles {
            guard let x = tile["x"] as? Int, let y = tile["y"] as? Int, let version = tile["version"] as? String,
                  let entry = listed["\(x)-\(y)"], OutlineReader.shapes(object: tile) != nil,
                  let alone = try? JSONSerialization.data(withJSONObject: tile) else { continue }
            _ = keep(alone, key: "\(x)-\(y)", version: version, box: entry.bbox)
        }
        save()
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
                return false
            }
            try append(part.data, to: file)
            state?.partials[name] = Partial(etag: part.etag, total: part.total)
            save()
            if have + part.data.count >= part.total { return true }
        }
    }

    private func allowed(_ started: Int, overMobile: Bool) async throws {
        let now = now(), current = await conditions()
        try still(started)
        if current.isLowPower || (current.isExpensive && !overMobile) { throw Stop.stop }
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
        do { state = try stateFile.read() ?? State() } catch { return nil }
        return state
    }

    private func save() {
        if let state { try? stateFile.write(state) }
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
        guard let current = state?.base else { return }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        where name.hasPrefix("base-") && name.hasSuffix(".pmtiles") && name != baseFile(current).lastPathComponent {
            try? FileManager.default.removeItem(at: folder.appending(path: name))
        }
    }

    private func keep(_ tile: Data, key: String, version: String, box: [Double]) -> Bool {
        guard tile.count <= Self.tileMax, let packed = try? (tile as NSData).compressed(using: .zlib) as Data else { return false }
        var options: Data.WritingOptions = [.atomic]
        #if os(iOS)
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        guard (try? packed.write(to: tileFile(key), options: options)) != nil else { return false }
        state?.tiles[key] = Tile(version: version, box: box)
        decoded[key] = nil
        isChanged = true
        return true
    }

    /// Gone, and asked for again the next time.
    private func drop(tile key: String) {
        try? FileManager.default.removeItem(at: tileFile(key))
        state?.tiles[key] = nil
        state?.indexETag = nil
        decoded[key] = nil
        checked["outlines"] = nil
        isChanged = true
        save()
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
        state?.partials[file.lastPathComponent] = nil
        save()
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
        while let data = try? handle.read(upToCount: 1 << 20), !data.isEmpty { hash.update(data: data) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
