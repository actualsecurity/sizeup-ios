import Foundation
import SizeUpAPI

/// Who there is for a rig that hasn't left. It only informs: the rig's status says what it is doing, and none of this
/// means that nothing is known, never that nobody is there.
public struct Manning: Hashable, Sendable {
    /// The strongest first.
    public enum State: Hashable, Sendable {
        case manned, driverComing, couldBe, crewComing
    }

    /// On their way to the station for it.
    public struct Comer: Hashable, Sendable, Identifiable {
        public let member: Member
        /// When they said so.
        public let at: Date
        public let eta: Date?
        public var id: String { member.id }
    }

    public let state: State
    /// Those who man it, or on duty and could.
    public let by: [Member]
    /// The soonest first.
    public let coming: [Comer]
    /// How many who drive it are in the area and not on duty. Never who.
    public let inArea: Int
    /// How many others are on duty at the firehouse, beside those in `by`.
    public let crew: Int
    /// How many are on their way for it and don't drive it.
    public let crewOnTheWay: Int
}

extension Manning {
    /// Nil for a state this version of the app has no word for.
    init?(_ said: Components.Schemas.Manning) {
        switch said.state {
        case "manned": state = .manned
        case "coming": state = .driverComing
        case "could_be": state = .couldBe
        case "crew_coming": state = .crewComing
        default: return nil
        }
        by = (said.by ?? []).map(Member.init)
        coming = (said.coming ?? []).map {
            Comer(member: Member($0.person), at: Date(timeIntervalSince1970: $0.at), eta: $0.etaAt.map(Date.init(timeIntervalSince1970:)))
        }
        (inArea, crew, crewOnTheWay) = (said.area ?? 0, said.crew ?? 0, said.crewComing ?? 0)
    }
}

/// The units alone, and the hub's mark of them.
public struct UnitList: Sendable {
    public let units: [Rig]
    public let asOf: Date
    /// Nil where the list came in parts: each part has its own.
    public let mark: String?
}

extension HubClient {
    /// Nil when nothing has changed since the answer marked `since`.
    public func units(since: String?) async throws(HubFailure) -> UnitList? {
        var all: [Components.Schemas.Unit] = [], after: String?
        while true {
            let next = after
            let answer = try await reaching { try await api.listUnits(query: .init(after: next, limit: 500), headers: .init(ifNoneMatch: next == nil ? since : nil)) }
            switch answer {
            case .ok(let ok):
                let page = try reading { try ok.body.json }
                all += page.items
                if let more = page.next, more != next {
                    after = more
                    continue
                }
                return UnitList(units: Rig.board(all), asOf: Date(timeIntervalSince1970: page.serverTime), mark: next == nil ? ok.headers.eTag : nil)
            case .notModified: return nil
            case .unauthorized: throw .signInNeeded
            case .serviceUnavailable: throw .busy
            case .badRequest: throw .unexpected
            case .default(let status, _): throw HubFailure(status: status)
            }
        }
    }
}
