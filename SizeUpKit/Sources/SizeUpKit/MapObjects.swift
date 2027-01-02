import CryptoKit
import Foundation
import Observation

/// What the map with no call reads from the hub (`/api/v1/map/...`, feature `map_objects`).
public enum MapRead: String, CaseIterable, Sendable {
    case roads, hydrants, firehouses, sites

    /// How often it is asked again while the page is in front, after the first ask as the page opens.
    var every: TimeInterval {
        switch self {
        case .roads, .hydrants, .sites: 60
        case .firehouses: 3600
        }
    }

    /// Kept on the phone, to be there with no signal. Closures are not: they end by themselves.
    var isKept: Bool { self == .hydrants || self == .firehouses }
}

public enum MapReply: Sendable {
    /// 304: what was read before is still right.
    case unchanged
    case new(Data, etag: String?)
    /// 429 or 503: `Retry-After`, when it was said.
    case later(after: TimeInterval?)
}

/// The hub's side of it: made from the generated client once the spec is on the hub's main.
public protocol MapSource: Sendable {
    func read(_ what: MapRead, etag: String?) async throws(HubFailure) -> MapReply
}

/// The hydrants, the whole county's as the hub has them: none here is not proof there is none.
public struct MapHydrants: Hashable, Sendable {
    public let credit: String
    public let hydrants: [Hydrant]

    public init(json: Data) throws {
        let said = try JSONDecoder().decode(Wire.self, from: json)
        credit = said.credit
        // (none that can be read is an answer this version can't read: never "there are no hydrants")
        let read = said.hydrants.compactMap(\.value)
        guard !read.isEmpty else { throw HubFailure.unexpected }
        hydrants = read.map { one in
            Hydrant(id: one.id, number: one.number, status: .init(code: one.status), grade: .init(tested: one.tested_class, assumed: one.assumed_class),
                    gallonsPerMinute: one.flow_gpm, lay: nil, straightFeet: 0, point: Point(latitude: one.lat, longitude: one.lon))
        }
    }

    private struct Wire: Decodable {
        let credit: String
        let hydrants: [Readable<One>]

        struct One: Decodable {
            let id, number, status: String
            let tested_class, assumed_class: String?
            let flow_gpm: Int?
            let lat, lon: Double
        }
    }
}

public struct MapStations: Hashable, Sendable {
    public struct Station: Hashable, Sendable {
        public let house: Firehouse
        public let short, address: String
        /// Whose home it is, by the snapshot's ids. Not who is in now.
        public let units: [String]
    }

    public let stations: [Station]
    public var houses: [Firehouse] { stations.map(\.house) }

    public init(json: Data) throws {
        stations = try JSONDecoder().decode(Wire.self, from: json).firehouses.compactMap(\.value).map { one in
            Station(house: Firehouse(id: one.id, name: one.name, point: Point(latitude: one.lat, longitude: one.lon), out: one.out,
                                     units: Set(one.units ?? [])),
                    short: one.short, address: one.address, units: one.units ?? [])
        }
    }

    private struct Wire: Decodable {
        let firehouses: [Readable<One>]

        struct One: Decodable {
            let id, name, short, address: String
            let lat, lon: Double
            let units: [String]?
            let out: Double?
        }
    }
}

/// Buildings with something to read, for this person: only that there is some.
public struct MapSites: Hashable, Sendable {
    public struct Site: Hashable, Sendable, Identifiable {
        public let id: String
        /// The building's outline, when one was found.
        public let building: String?
        /// What is opened here is this building's.
        public let point: Point
    }

    public let sites: [Site]

    public init(json: Data) throws {
        sites = try JSONDecoder().decode(Wire.self, from: json).sites.compactMap(\.value).map {
            Site(id: $0.id, building: $0.building, point: Point(latitude: $0.lat, longitude: $0.lon))
        }
    }

    private struct Wire: Decodable {
        let sites: [Readable<One>]

        struct One: Decodable {
            let id: String
            let building: String?
            let lat, lon: Double
        }
    }
}

/// Reads them while the page is in front, and keeps what was read: a failed ask never empties the map. Reading,
/// checking and writing an answer is done off the main thread: the hydrants are megabytes.
@Observable @MainActor
public final class MapObjects {
    public private(set) var roads: MapRoads?
    public private(set) var hydrants: MapHydrants?
    public private(set) var firehouses: MapStations?
    public private(set) var sites: MapSites?
    /// Those the last ask for gave nothing that can be read, from a hub that has them.
    private var unread: Set<MapRead> = []
    /// When the hub last said that what is held is right, by the phone's clock.
    private(set) var confirmed: [MapRead: Date] = [:]

    private struct Copy: Codable, Sendable {
        let data: Data
        let etag: String?
    }

    /// When the hub last confirmed a copy, and which: it says nothing of any other.
    private struct Stamp: Codable, Sendable {
        let mark: String
        let at: Date
    }

    private enum Read: Sendable { case roads(MapRoads), hydrants(MapHydrants), firehouses(MapStations), sites(MapSites) }

    private let source: (any MapSource)?
    private let folder: URL?
    private let now: () -> Date
    private var copies: [MapRead: Copy] = [:]
    /// The mark of the copy held, and of the one on disk: they differ when it couldn't be written.
    private var held: [MapRead: String] = [:]
    private var written: [MapRead: String] = [:]
    private var due: [MapRead: Date] = [:]
    @ObservationIgnored private var loading: Task<Void, Never>?
    /// Nothing is held or kept: not to be cleared again.
    @ObservationIgnored private var isCleared = false
    /// Moves on when all is dropped: what was being read or written then is not taken.
    @ObservationIgnored private var generation = 0

    public init(source: (any MapSource)?, folder: URL?, now: @escaping () -> Date = Date.init) {
        (self.source, self.folder, self.now) = (source, folder, now)
    }

    /// The copies kept on the phone, taken up once.
    public func loadKept() async {
        if loading == nil { loading = Task { await load() } }
        await loading?.value
    }

    private func load() async {
        let started = generation
        for what in MapRead.allCases where what.isKept {
            guard let file = file(what), let stamp = stamp(what) else { continue }
            let kept = await Task.detached(priority: .userInitiated) { () -> (Copy, Read, String, Stamp?)? in
                guard let copy = (try? file.read()) ?? nil, let read = Self.parse(copy.data, as: what) else { return nil }
                return (copy, read, Self.mark(copy.data), (try? stamp.read()) ?? nil)
            }.value
            guard generation == started else { return }
            guard let (copy, read, mark, stamped) = kept, copies[what] == nil else { continue }
            take(read)
            copies[what] = copy
            (held[what], written[what], isCleared) = (mark, mark, false)
            if let stamped, stamped.mark == mark { confirmed[what] = stamped.at }
        }
    }

    /// For as long as the page is in front: the task is cancelled when it isn't. Everything is asked for as it opens.
    public func follow(features: [String: Bool]?) async {
        askAll()
        while !Task.isCancelled {
            await readDue(features: features)
            try? await Task.sleep(for: .seconds(1))
        }
    }

    /// Everything is asked for at the next turn: the page opens.
    func askAll() { due = [:] }
    func ask(_ what: MapRead) { due[what] = nil }

    /// Without the feature nothing is asked and nothing is held: the page is as it was. Features not yet read (nil or
    /// empty) say nothing, and change nothing.
    func readDue(features: [String: Bool]?, only: Set<MapRead>? = nil) async {
        await loadKept()
        guard let features, !features.isEmpty else { return }
        guard features["map_objects"] == true else {
            if !isCleared { forget() }
            return
        }
        guard let source else { return }
        let started = generation
        for what in MapRead.allCases where only?.contains(what) ?? true {
            if what == .sites, features["site_info"] != true { drop(what); continue }
            guard now() >= due[what] ?? .distantPast else { continue }
            var wait = what.every
            do throws(HubFailure) {
                let reply = try await source.read(what, etag: copies[what]?.etag)
                guard !Task.isCancelled, generation == started else { return }
                switch reply {
                case .unchanged:
                    if copies[what] != nil {
                        unread.remove(what)
                        said(what)
                    }
                case .later(let after): wait = min(60, max(1, after ?? 10))
                case .new(let data, let etag):
                    let made = await Task.detached(priority: .userInitiated) { Self.parse(data, as: what).map { ($0, Self.mark(data)) } }.value
                    guard generation == started else { return }
                    // (one that can't be read leaves the last good one, and is asked for whole again)
                    guard let (read, mark) = made else {
                        unread.insert(what)
                        break
                    }
                    take(read)
                    let copy = Copy(data: data, etag: etag)
                    (copies[what], held[what], isCleared) = (copy, mark, false)
                    unread.remove(what)
                    if let folder, let file = file(what) {
                        let isWritten = await Task.detached(priority: .utility) { Self.keep(copy, in: file, of: folder) }.value
                        // (dropped while it was written: it is not to stay)
                        guard generation == started else { return file.remove() }
                        if isWritten { written[what] = mark }
                    }
                    said(what)
                }
            } catch {
                guard generation == started else { return }
                if error == .signInNeeded || error == .accountInactive { return forget() }
                // (the first build of an answer, or a handover: soon again. Not served: nothing of it is shown)
                if error == .busy { wait = 10 }
                if error == .notServed { drop(what) } else { unread.insert(what) }
            }
            due[what] = now().addingTimeInterval(wait)
        }
    }

    /// The closures were asked for and there are none to show: never "none".
    public var isRoadsUnread: Bool { roads == nil && unread.contains(.roads) }
    /// The same for the hydrants, which were never read.
    public var isHydrantsUnread: Bool { hydrants == nil && unread.contains(.hydrants) }

    /// Since when the copy of this has been all there is, when that is worth saying; nil while it is current.
    public func oldSince(_ what: MapRead) -> Date? {
        guard copies[what] != nil else { return nil }
        let read = confirmed[what] ?? .distantPast
        return now().timeIntervalSince(read) > max(150, what.every * 2) ? read : nil
    }

    /// The closures and notices as the page shows them now; nil before any were read.
    public var roadsShown: MapRoads.Shown? { roads?.shown(at: now(), oldSince: oldSince(.roads)) }

    /// Signed out, or the feature is off.
    public func forget() {
        generation += 1
        for what in MapRead.allCases { drop(what) }
        due = [:]
        isCleared = true
    }

    private func said(_ what: MapRead) {
        confirmed[what] = now()
        // (stamped only when what is on disk is what was confirmed)
        guard let mark = held[what], written[what] == mark else { return }
        try? stamp(what)?.write(Stamp(mark: mark, at: now()))
    }

    private func drop(_ what: MapRead) {
        (copies[what], confirmed[what], held[what], written[what]) = (nil, nil, nil, nil)
        unread.remove(what)
        file(what)?.remove()
        stamp(what)?.remove()
        switch what {
        case .roads: roads = nil
        case .hydrants: hydrants = nil
        case .firehouses: firehouses = nil
        case .sites: sites = nil
        }
    }

    private func take(_ read: Read) {
        switch read {
        case .roads(let new): roads = new
        case .hydrants(let new): hydrants = new
        case .firehouses(let new): firehouses = new
        case .sites(let new): sites = new
        }
    }

    private nonisolated static func parse(_ data: Data, as what: MapRead) -> Read? {
        switch what {
        case .roads: (try? MapRoads(json: data)).map(Read.roads)
        case .hydrants: (try? MapHydrants(json: data)).map(Read.hydrants)
        case .firehouses: (try? MapStations(json: data)).map(Read.firehouses)
        case .sites: (try? MapSites(json: data)).map(Read.sites)
        }
    }

    /// The folder is made first: nothing else makes it.
    private nonisolated static func keep(_ copy: Copy, in file: KeptFile<Copy>, of folder: URL) -> Bool {
        folder.makeKept()
        return (try? file.write(copy)) != nil
    }

    private nonisolated static func mark(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    private func file(_ what: MapRead) -> KeptFile<Copy>? {
        what.isKept ? folder.map { KeptFile($0.appending(path: "map-\(what.rawValue).json")) } : nil
    }

    /// (beside the copy, so that a copy of megabytes isn't written again each time it is only confirmed)
    private func stamp(_ what: MapRead) -> KeptFile<Stamp>? {
        what.isKept ? folder.map { KeptFile($0.appending(path: "map-\(what.rawValue)-read.json")) } : nil
    }
}

extension URL {
    /// A folder for what is kept on this phone: out of the backup.
    func makeKept() {
        try? FileManager.default.createDirectory(at: self, withIntermediateDirectories: true)
        var folder = self, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
    }
}
