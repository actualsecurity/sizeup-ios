import Foundation
import SizeUpAPI

extension HubClient: CardHub {
    public func cardFeatures() async throws(HubFailure) -> CardFeatures {
        switch try await reaching({ try await api.getMeta() }) {
        case .ok(let ok):
            let on = try reading { try ok.body.json }.features.additionalProperties
            return CardFeatures(updates: on["live_card"] == true, starts: on["live_card_start"] == true)
        case .default(let status, _): throw HubFailure(status: status)
        }
    }

    public func keepCard(_ card: CardAddress, isSandbox: Bool, seq: Int) async throws(HubFailure) {
        let body = Components.Schemas.CardToken(token: Self.hex(card.token), environment: isSandbox ? .sandbox : .production,
                                                activityId: card.activity, incident: card.incident, seq: seq)
        switch try await reaching({ try await api.putMyCard(body: .json(body)) }) {
        case .noContent: return
        case .unauthorized: throw .signInNeeded
        case .forbidden: throw .notAllowed
        case .notFound: throw .notServed
        // (409: the phone isn't registered for alerts yet; it will be)
        case .conflict, .tooManyRequests, .serviceUnavailable: throw .busy
        case .badRequest, .contentTooLarge: throw .unexpected
        case .default(let status, _): throw HubFailure(status: status)
        }
    }

    public func dropCard(activity: String, seq: Int) async throws(HubFailure) {
        switch try await reaching({ try await api.deleteMyCard(query: .init(activityId: activity, seq: seq)) }) {
        case .noContent: return
        case .badRequest: throw .unexpected
        case .unauthorized: throw .signInNeeded
        case .forbidden: throw .notAllowed
        case .notFound: throw .notServed
        case .tooManyRequests, .serviceUnavailable: throw .busy
        case .default(let status, _): throw HubFailure(status: status)
        }
    }

    public func keepCardStart(_ token: Data, isSandbox: Bool, seq: Int) async throws(HubFailure) {
        let body = Components.Schemas.CardStartToken(token: Self.hex(token), environment: isSandbox ? .sandbox : .production, seq: seq)
        switch try await reaching({ try await api.putMyCardStart(body: .json(body)) }) {
        case .noContent: return
        case .unauthorized: throw .signInNeeded
        case .forbidden: throw .notAllowed
        case .notFound: throw .notServed
        case .conflict, .tooManyRequests, .serviceUnavailable: throw .busy
        case .badRequest, .contentTooLarge: throw .unexpected
        case .default(let status, _): throw HubFailure(status: status)
        }
    }

    public func dropCardStart(seq: Int) async throws(HubFailure) {
        switch try await reaching({ try await api.deleteMyCardStart(query: .init(seq: seq)) }) {
        case .noContent: return
        case .badRequest: throw .unexpected
        case .unauthorized: throw .signInNeeded
        case .forbidden: throw .notAllowed
        case .notFound: throw .notServed
        case .tooManyRequests, .serviceUnavailable: throw .busy
        case .default(let status, _): throw HubFailure(status: status)
        }
    }

    private static func hex(_ token: Data) -> String { token.map { String(format: "%02x", $0) }.joined() }
}
