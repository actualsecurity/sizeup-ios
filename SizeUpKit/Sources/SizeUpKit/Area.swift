import Foundation
import SizeUpAPI

/// The person's in-the-area sharing as the hub has it, and the circles it wants watched.
public struct AreaState: Equatable, Sendable {
    /// "on", "paused" or "off".
    public var sharing: String
    public var isThisPhone: Bool
    public var regions: [Presence.Region]
    public var lastSeq: Int?

    public init(sharing: String, isThisPhone: Bool, regions: [Presence.Region], lastSeq: Int?) {
        (self.sharing, self.isThisPhone, self.regions, self.lastSeq) = (sharing, isThisPhone, regions, lastSeq)
    }
}

/// What the person wants of their sharing.
public enum AreaSharing: String, Codable, Sendable { case on, paused, off }

/// What the hub made of a write.
public enum AreaAnswer: Equatable, Sendable {
    case taken(sharing: String, isThisPhone: Bool, lastSeq: Int?)
    /// Sharing is off or paused, or another of the person's phones reports: this one stops.
    case stopped
    /// The hub knows another write by this count.
    case countUsed
    case refused
}

public protocol AreaHub: Sendable {
    func area() async throws(HubFailure) -> AreaState
    func shareArea(_ sharing: AreaSharing, seq: Int, age: TimeInterval) async throws(HubFailure) -> AreaAnswer
    func reportArea(_ report: Presence.Report, seq: Int) async throws(HubFailure) -> AreaAnswer
    /// The person's own company's firehouse; nil where there is none to say.
    func homeFirehouse() async throws(HubFailure) -> String?
}

extension HubClient: AreaHub {
    public func homeFirehouse() async throws(HubFailure) -> String? { try await profile()?.homeFirehouse }

    public func area() async throws(HubFailure) -> AreaState {
        switch try await reaching({ try await api.getArea() }) {
        case .ok(let ok):
            let area = try reading { try ok.body.json }
            // (a kind of circle this version doesn't know is not watched)
            let regions = (area.regions ?? []).compactMap { region in
                Presence.Region.Kind(rawValue: region.kind).map { Presence.Region(id: region.id, kind: $0, latitude: region.lat, longitude: region.lon, radius: region.radiusM) }
            }
            return AreaState(sharing: area.mine.sharing, isThisPhone: area.mine.thisDevice, regions: regions, lastSeq: area.lastSeq)
        case .unauthorized: throw .signInNeeded
        case .forbidden: throw .notAllowed
        case .notFound: throw .notServed
        case .tooManyRequests, .serviceUnavailable: throw .busy
        case .notModified: throw .unexpected
        case .default(let status, _): throw HubFailure(status: status)
        }
    }

    public func shareArea(_ sharing: AreaSharing, seq: Int, age: TimeInterval) async throws(HubFailure) -> AreaAnswer {
        let body = Components.Schemas.AreaSharingWrite(sharing: sharing == .on ? .on : sharing == .paused ? .paused : .off, seq: seq, ageS: min(age, 86400))
        switch try await reaching({ try await api.putMyAreaSharing(body: .json(body)) }) {
        case .ok(let ok):
            let said = try reading { try ok.body.json }
            return .taken(sharing: said.current.sharing, isThisPhone: said.current.thisDevice, lastSeq: said.lastSeq)
        case .unprocessableContent: return .countUsed
        case .badRequest: return .refused
        case .unauthorized: throw .signInNeeded
        case .forbidden: throw .notAllowed
        case .notFound: throw .notServed
        case .tooManyRequests, .serviceUnavailable: throw .busy
        case .default(let status, _): throw HubFailure(status: status)
        }
    }

    /// In or out, and which firehouse: there is nothing else to put in it.
    public func reportArea(_ report: Presence.Report, seq: Int) async throws(HubFailure) -> AreaAnswer {
        let body = Components.Schemas.AreaReport(inside: report.inside, at: report.at, forS: report.forSeconds, seq: seq, ageS: min(report.ageSeconds, 86400))
        switch try await reaching({ try await api.putMyArea(body: .json(body)) }) {
        case .ok(let ok):
            let said = try reading { try ok.body.json }
            return .taken(sharing: said.current.sharing, isThisPhone: said.current.thisDevice, lastSeq: said.lastSeq)
        case .conflict: return .stopped
        case .unprocessableContent: return .countUsed
        case .badRequest: return .refused
        case .unauthorized: throw .signInNeeded
        case .forbidden: throw .notAllowed
        case .notFound: throw .notServed
        case .tooManyRequests, .serviceUnavailable: throw .busy
        case .default(let status, _): throw HubFailure(status: status)
        }
    }
}
