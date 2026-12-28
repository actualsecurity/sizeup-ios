import Foundation
import SizeUpAPI

/// A call of the last day that is over, for the list of them; `sizeUp` has the rest.
public struct ClosedCall: Sendable, Identifiable {
    public let call: SizeUp
    public let closed: Date?
    /// How it was closed; empty when that isn't recorded.
    public let outcome: String
    public var id: SizeUp.ID { call.id }

    init(_ one: Components.Schemas.Incident, asOf: Double, names: Names = .bundled) {
        call = SizeUp(one, asOf: asOf, names: names)
        closed = one.closedAt.map(Date.init(timeIntervalSince1970:))
        outcome = one.disposition.isEmpty ? "" : names.disposition(one.disposition, one.dispositionName)
    }
}

extension HubClient {
    /// Those closed in the last day, the last closed first. One dismissed was never a call.
    public func closedCalls() async throws(HubFailure) -> [ClosedCall] {
        let answer = try await reaching { try await api.listIncidents(query: .init(limit: 200, state: .recent)) }
        switch answer {
        case .ok(let ok):
            let page = try reading { try ok.body.json }
            return page.items.filter { $0.status == "closed" }.map { ClosedCall($0, asOf: page.serverTime) }
                .sorted { ($0.closed ?? $0.call.created) > ($1.closed ?? $1.call.created) }
        case .unauthorized: throw .signInNeeded
        case .serviceUnavailable: throw .busy
        case .badRequest, .notModified: throw .unexpected
        case .default(let status, _): throw HubFailure(status: status)
        }
    }
}
