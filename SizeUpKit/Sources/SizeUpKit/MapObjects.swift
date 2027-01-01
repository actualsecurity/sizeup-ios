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
            Station(house: Firehouse(id: one.id, name: one.name, point: Point(latitude: one.lat, longitude: one.lon)),
                    short: one.short, address: one.address, units: one.units ?? [])
        }
    }

    private struct Wire: Decodable {
        let firehouses: [Readable<One>]

        struct One: Decodable {
            let id, name, short, address: String
            let lat, lon: Double
            let units: [String]?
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

/// Reads them while the page is in front, and keeps what was read: a failed ask never empties the map.
@Observable @MainActor
public final class MapObjects {
    public private(set) var roads: MapRoads?
    public private(set) var hydrants: MapHydrants?
    public private(set) var firehouses: MapStations?
    public private(set) var sites: MapSites?
    /// The last ask for the closures gave none that can be read, from a hub that has them.
    public private(set) var isRoadsUnread = false
    /// When the hub last said that what is held is right, by the phone's clock.
    private(set) var confirmed: [MapRead: Date] = [:]

    private struct Copy: Codable {
        let data: Data
        let etag: String?
    }

    /// When the hub last confirmed a copy, and which: it says nothing of any other.
    private struct Stamp: Codable {
        let mark: String
        let at: Date
    }

    private let source: (any MapSource)?
    private let folder: URL?
    private let now: () -> Date
    private var copies: [MapRead: Copy] = [:]
    /// The mark of the copy held, and of the one on disk: they differ when it couldn't be written.
    private var held: [MapRead: String] = [:]
    private var written: [MapRead: String] = [:]
    private var due: [MapRead: Date] = [:]

    public init(source: (any MapSource)?, folder: URL?, now: @escaping () -> Date = Date.init) {
        (self.source, self.folder, self.now) = (source, folder, now)
        for what in MapRead.allCases where what.isKept {
            guard let copy = (try? file(what)?.read()) ?? nil, take(copy.data, as: what) else { continue }
            copies[what] = copy
            let mark = Self.mark(copy.data)
            (held[what], written[what]) = (mark, mark)
            if let stamp = (try? stamp(what)?.read()) ?? nil, stamp.mark == mark { confirmed[what] = stamp.at }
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

    /// Without the feature nothing is asked and nothing is held: the page is as it was. Features not yet read (nil or
    /// empty) say nothing, and change nothing.
    func readDue(features: [String: Bool]?) async {
        guard let features, !features.isEmpty else { return }
        guard features["map_objects"] == true else { return forget() }
        guard let source else { return }
        for what in MapRead.allCases {
            if what == .sites, features["site_info"] != true { drop(what); continue }
            guard now() >= due[what] ?? .distantPast else { continue }
            var wait = what.every
            do throws(HubFailure) {
                let reply = try await source.read(what, etag: copies[what]?.etag)
                guard !Task.isCancelled else { return }
                switch reply {
                case .unchanged:
                    if copies[what] != nil { said(what) }
                    if what == .roads { isRoadsUnread = roads == nil }
                case .later(let after): wait = min(60, max(1, after ?? 10))
                case .new(let data, let etag):
                    // (one that can't be read leaves the last good one, and is asked for whole again)
                    if take(data, as: what) {
                        let copy = Copy(data: data, etag: etag)
                        copies[what] = copy
                        held[what] = Self.mark(data)
                        if let file = file(what), (try? file.write(copy)) != nil { written[what] = held[what] }
                        said(what)
                    }
                    if what == .roads { isRoadsUnread = roads == nil }
                }
            } catch {
                if error == .signInNeeded || error == .accountInactive { return forget() }
                // (the first build of an answer, or a handover: soon again. Not served: nothing of it is shown)
                if error == .busy { wait = 10 }
                if error == .notServed { drop(what) } else if what == .roads { isRoadsUnread = roads == nil }
            }
            due[what] = now().addingTimeInterval(wait)
        }
    }

    /// Since when the copy of this has been all there is, when that is worth saying; nil while it is current.
    public func oldSince(_ what: MapRead) -> Date? {
        guard copies[what] != nil else { return nil }
        let read = confirmed[what] ?? .distantPast
        return now().timeIntervalSince(read) > max(150, what.every * 2) ? read : nil
    }

    /// The closures and notices as the page shows them now; nil before any were read.
    public var roadsShown: MapRoads.Shown? { roads?.shown(at: now(), isOld: oldSince(.roads) != nil) }

    /// Signed out, or the feature is off.
    public func forget() {
        for what in MapRead.allCases { drop(what) }
        due = [:]
    }

    private func said(_ what: MapRead) {
        confirmed[what] = now()
        // (stamped only when what is on disk is what was confirmed)
        guard let mark = held[what], written[what] == mark else { return }
        try? stamp(what)?.write(Stamp(mark: mark, at: now()))
    }

    private func drop(_ what: MapRead) {
        (copies[what], confirmed[what], held[what], written[what]) = (nil, nil, nil, nil)
        file(what)?.remove()
        stamp(what)?.remove()
        switch what {
        case .roads: (roads, isRoadsUnread) = (nil, false)
        case .hydrants: hydrants = nil
        case .firehouses: firehouses = nil
        case .sites: sites = nil
        }
    }

    private func take(_ data: Data, as what: MapRead) -> Bool {
        do {
            switch what {
            case .roads: roads = try MapRoads(json: data)
            case .hydrants: hydrants = try MapHydrants(json: data)
            case .firehouses: firehouses = try MapStations(json: data)
            case .sites: sites = try MapSites(json: data)
            }
            return true
        } catch { return false }
    }

    private static func mark(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    private func file(_ what: MapRead) -> KeptFile<Copy>? {
        what.isKept ? folder.map { KeptFile($0.appending(path: "map-\(what.rawValue).json")) } : nil
    }

    /// (beside the copy, so that a copy of megabytes isn't written again each time it is only confirmed)
    private func stamp(_ what: MapRead) -> KeptFile<Stamp>? {
        what.isKept ? folder.map { KeptFile($0.appending(path: "map-\(what.rawValue)-read.json")) } : nil
    }
}
