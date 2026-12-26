import Foundation
import Observation
import SizeUpAPI

/// Map points the app doesn't ship with, read from the hub after sign-in: catenary pole numbers and mileposts
/// (sizeup docs/mobile-api.md 5.3).
public struct HubLayer: Codable, Hashable, Sendable {
    public struct Spot: Codable, Hashable, Sendable {
        public let latitude, longitude: Double
        /// "pole", "milepost" or "tenth".
        public let kind, label: String
        /// A highway point's road; empty for the railroad.
        public let route: String

        public init(latitude: Double, longitude: Double, kind: String, label: String, route: String = "") {
            (self.latitude, self.longitude, self.kind, self.label, self.route) = (latitude, longitude, kind, label, route)
        }
    }

    public enum Key: String, CaseIterable, Codable, Sendable {
        case railPoles = "rail-poles", railMileposts = "rail-mileposts", highwayMileposts = "highway-mileposts"
    }

    /// One layer as the hub lists it.
    public struct Listing: Hashable, Sendable {
        public let key, version, credit: String
        public init(key: String, version: String, credit: String) { (self.key, self.version, self.credit) = (key, version, credit) }
    }

    public let key: Key
    public let version, credit: String
    public let spots: [Spot]

    public init(key: Key, version: String, credit: String, spots: [Spot]) {
        (self.key, self.version, self.credit, self.spots) = (key, version, credit, spots)
    }
}

public protocol LayerHub: Sendable {
    func layers() async throws(HubFailure) -> [HubLayer.Listing]
    func layer(_ key: String) async throws(HubFailure) -> (version: String, spots: [HubLayer.Spot])
}

extension HubClient: LayerHub {
    public func layers() async throws(HubFailure) -> [HubLayer.Listing] {
        let answer = try await reaching { try await api.listLayers() }
        switch answer {
        case .ok(let ok): return try reading { try ok.body.json }.layers.map { HubLayer.Listing(key: $0.key, version: $0.version, credit: $0.credit) }
        case .unauthorized: throw .signInNeeded
        case .forbidden: throw .notAllowed
        case .notFound: throw .notServed
        case .tooManyRequests, .serviceUnavailable: throw .busy
        case .notModified: throw .unexpected
        case .default(let status, _): throw HubFailure(status: status)
        }
    }

    public func layer(_ key: String) async throws(HubFailure) -> (version: String, spots: [HubLayer.Spot]) {
        let answer = try await reaching { try await api.getLayer(path: .init(key: key)) }
        switch answer {
        case .ok(let ok):
            let layer = try reading { try ok.body.json }
            return (layer.version, layer.points.map {
                HubLayer.Spot(latitude: $0.lat, longitude: $0.lon, kind: $0.kind.rawValue, label: $0.label, route: $0.route ?? "")
            })
        case .unauthorized: throw .signInNeeded
        case .forbidden: throw .notAllowed
        case .notFound: throw .notServed
        case .tooManyRequests, .serviceUnavailable: throw .busy
        case .notModified: throw .unexpected
        case .default(let status, _): throw HubFailure(status: status)
        }
    }
}

/// The phone's copy of the hub's layers: kept between runs, read again when the hub's version differs, removed at sign-out.
@Observable @MainActor
public final class HubLayers {
    public private(set) var layers: [HubLayer] = []

    @ObservationIgnored private let hub: (any LayerHub)?
    /// Nil for a local hub's made-up device: nothing outlives a run there.
    @ObservationIgnored private let folder: URL?
    /// Counts the sign-outs, so that nothing read before one is kept after it.
    @ObservationIgnored private var forgotten = 0
    @ObservationIgnored private var isLoaded = false
    @ObservationIgnored private var checked: ContinuousClock.Instant?

    /// Between two looks at the hub's list: it changes a few times a year.
    private static let often: Duration = .seconds(3600)

    public init(hub: (any LayerHub)?, folder: URL?) { (self.hub, self.folder) = (hub, folder) }

    /// The copy on the phone, at once; then the hub's list, now and then until cancelled.
    public func follow() async {
        load()
        while !Task.isCancelled {
            if let checked, checked.duration(to: .now) < Self.often {
                try? await Task.sleep(until: checked.advanced(by: Self.often), clock: .continuous)
                continue
            }
            if await read() { checked = .now } else { try? await Task.sleep(for: .seconds(300 + .random(in: 0...60))) }
        }
    }

    public func load() {
        guard !isLoaded, let folder else { return }
        isLoaded = true
        layers = HubLayer.Key.allCases.compactMap { key in
            (try? Data(contentsOf: Self.file(key, in: folder))).flatMap { try? JSONDecoder().decode(HubLayer.self, from: $0) }
        }
    }

    /// Reads what differs. False: try again soon. A layer the hub stops listing stays: that is no reason to lose it.
    @discardableResult
    public func read() async -> Bool {
        guard let hub else { return true }
        let before = forgotten
        do throws(HubFailure) {
            for listed in try await hub.layers() {
                guard let key = HubLayer.Key(rawValue: listed.key) else { continue }
                let have = layers.first { $0.key == key }
                if have?.version == listed.version, have?.credit == listed.credit { continue }
                let new: HubLayer
                if let have, have.version == listed.version {
                    new = HubLayer(key: key, version: have.version, credit: listed.credit, spots: have.spots)
                } else {
                    let read = try await hub.layer(listed.key)
                    new = HubLayer(key: key, version: read.version, credit: listed.credit, spots: read.spots)
                }
                guard forgotten == before, !Task.isCancelled else { return true }
                keep(new)
            }
            return true
        } catch {
            // (a hub without layers: no use asking again soon)
            return error == .notServed
        }
    }

    /// Signed out: the copy goes.
    public func forget() {
        forgotten += 1
        (layers, checked) = ([], nil)
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    private func keep(_ layer: HubLayer) {
        layers = (layers.filter { $0.key != layer.key } + [layer]).sorted { $0.key.rawValue < $1.key.rawValue }
        guard var folder, let data = try? JSONEncoder().encode(layer) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // (it can be read again: it has no place in a backup)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        var options: Data.WritingOptions = .atomic
        #if os(iOS)
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        try? data.write(to: Self.file(layer.key, in: folder), options: options)
    }

    private static func file(_ key: HubLayer.Key, in folder: URL) -> URL { folder.appending(path: "\(key.rawValue).json") }
}
