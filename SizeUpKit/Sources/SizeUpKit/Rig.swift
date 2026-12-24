import Foundation
import SizeUpAPI

/// A unit on the department's board, or anyone's that is on a call.
public struct Rig: Hashable, Sendable, Identifiable {
    public enum State: Hashable, Sendable {
        case onCall(UnitOnCall.Progress)
        case available
        /// Why, when the hub was told.
        case outOfService(String)
        /// Neither: staging, out at, or a status this version of the app has no word for.
        case other
    }

    public let id, name: String
    /// "Engine 60", "Chief of Department"; empty when it has none.
    public let title: String
    /// The hub's code: "engine", "ladder".
    public let kind: String
    public let status: String
    /// Since when it has had that status.
    public let since: Date?
    public let state: State
    public let isOurs: Bool
    public let callIDs: [SizeUp.ID]
}

extension Rig {
    init(_ unit: Components.Schemas.Unit, names: Names) {
        id = unit.id
        name = unit.name
        title = unit.title
        kind = unit.kind
        status = names.status(unit.status)
        since = unit.statusAt.map(Date.init(timeIntervalSince1970:))
        isOurs = unit.board == "main"
        callIDs = unit.incidentIds
        // On a call first: a unit marked out of service while it is on one is still there.
        state = if !unit.incidentIds.isEmpty { .onCall(names.progress(unit.status)) }
            else if !unit.outOfService.isEmpty || names.isOutOfService(unit.status) { .outOfService(unit.outOfService) }
            else if names.progress(unit.status) == .clear { .available }
            else { .other }
    }

    /// Those worth a responder's time: ours, and anyone's on a call. The hub's own order is kept.
    static func board(_ units: [Components.Schemas.Unit], names: Names = .bundled) -> [Rig] {
        units.filter { $0.board == "main" || !$0.incidentIds.isEmpty }.map { Rig($0, names: names) }
    }
}
