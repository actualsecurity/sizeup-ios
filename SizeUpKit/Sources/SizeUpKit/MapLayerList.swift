import Foundation

/// The Layers list, as data: more groups can be added here without touching the page.
public struct MapLayerGroup: Hashable, Sendable, Identifiable {
    public struct Row: Hashable, Sendable, Identifiable {
        public enum Default: Hashable, Sendable { case on, off, whenItMatters }
        /// Where what it shows comes from.
        public enum Source: Hashable, Sendable {
            case call
            case builtIn(MapLayers.Group)
            case aerial
        }

        /// What a person's choice is kept by.
        public let id: String
        public let name: String
        public let byDefault: Default
        public let source: Source
    }

    public let id, title: String
    public let rows: [Row]

    public init(id: String, title: String, rows: [Row]) { (self.id, self.title, self.rows) = (id, title, rows) }

    public static let all = [
        MapLayerGroup(id: "call", title: "This call", rows: [
            Row(id: "hydrants", name: "Hydrants", byDefault: .on, source: .call),
            Row(id: "closures", name: "Closed streets", byDefault: .on, source: .call),
            Row(id: "points", name: "Site points", byDefault: .on, source: .call),
            Row(id: "rigs", name: "Rigs", byDefault: .on, source: .call),
        ]),
        MapLayerGroup(id: "around", title: "Around it", rows: [
            Row(id: "railroad", name: "Railroad mileposts and tracks", byDefault: .whenItMatters, source: .builtIn(.railroad)),
            Row(id: "highway", name: "Highway exits and mileposts", byDefault: .whenItMatters, source: .builtIn(.highway)),
            Row(id: "aerial", name: "Aerial photo", byDefault: .off, source: .aerial),
        ]),
    ]
}

/// What the person switched, kept by row id. An id this version doesn't know is kept and ignored.
public struct MapLayerChoices: Hashable, Sendable {
    public private(set) var chosen: [String: Bool]

    public init(stored: String = "") {
        chosen = (try? JSONDecoder().decode([String: Bool].self, from: Data(stored.utf8))) ?? [:]
    }

    public var stored: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(chosen)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    public func isOn(_ row: MapLayerGroup.Row, matters: Bool = false) -> Bool {
        chosen[row.id] ?? (row.byDefault == .on || row.byDefault == .whenItMatters && matters)
    }

    public mutating func set(_ id: String, _ isOn: Bool) { chosen[id] = isOn }

    /// A call's own choices: every new call starts at the defaults.
    private struct Call: Codable {
        let id: String
        let chosen: [String: Bool]
    }

    /// Of the calls switched last: more are not open at once.
    private static let calls = 8

    private static func read(_ stored: String) -> [Call] { (try? JSONDecoder().decode([Call].self, from: Data(stored.utf8))) ?? [] }

    public init(stored: String, call: String) {
        chosen = Self.read(stored).first { $0.id == call }?.chosen ?? [:]
    }

    /// `stored` with this call's choices in it.
    public func stored(in stored: String, call: String) -> String {
        let all = [Call(id: call, chosen: chosen)] + Self.read(stored).filter { $0.id != call }
        return (try? JSONEncoder().encode(Array(all.prefix(Self.calls)))).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}
