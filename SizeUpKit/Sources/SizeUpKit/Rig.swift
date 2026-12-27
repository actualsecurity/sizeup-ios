import Foundation
import SizeUpAPI

/// A unit on the department's board, or anyone's that is on a call.
public struct Rig: Hashable, Sendable, Identifiable {
    public enum State: Hashable, Sendable {
        case onCall(UnitOnCall.Progress)
        case available
        case outOfService
        /// Neither: it didn't respond, was cancelled, is staging, or has a status this version of the app has no word for.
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
    /// Why it is out of service, when the hub was told.
    public let reason: String
    public let isSpare: Bool
    public let callIDs: [SizeUp.ID]
    /// On its call only by the full department rule, and nothing says it went: shown lighter.
    public let isAssumed: Bool
    /// One of the department's own, on its own board. "DPT" and a number is not a rig.
    public let isOurs: Bool
}

extension SizeUp {
    /// Our rigs that went and haven't cleared: not one put on by the full department rule alone.
    public func ours(of board: [Rig]) -> [UnitOnCall] {
        let ours = Set(board.filter(\.isOurs).map(\.id))
        return units.filter { ours.contains($0.id) && !$0.isAssumed && $0.progress != .clear }
    }
}

extension Rig {
    init(_ unit: Components.Schemas.Unit, names: Names) {
        isAssumed = unit.assumed ?? false
        id = unit.id
        isOurs = unit.board == "main" && unit.name.wholeMatch(of: /DPT\d+/) == nil
        name = unit.name
        title = unit.title
        kind = unit.kind
        // (a status the admins added has its name from the hub; the code only where nobody has a name for it)
        status = unit.status.isEmpty ? "Status not known" : names.statuses[unit.status]?.name ?? unit.statusName ?? unit.status
        since = unit.statusAt.map(Date.init(timeIntervalSince1970:))
        reason = unit.outOfService
        isSpare = unit.spare
        callIDs = unit.incidentIds
        // On a call first: a unit marked out of service while it is on one is still there.
        state = if !unit.incidentIds.isEmpty { .onCall(names.progress(unit.status)) }
            else if !unit.outOfService.isEmpty || names.isOutOfService(unit.status) { .outOfService }
            else if Self.ready.contains(unit.status) { .available }
            else { .other }
    }

    /// Available and at quarters. Not every status that frees a unit from a call says it can go: one that failed to
    /// respond is free too.
    private static let ready: Set = ["AV", "AQ"]

    /// Those worth a responder's time: ours, and anyone's on a call. The hub's own order is kept. "DPT" and a number is
    /// not a rig: it stands for a department until that names one.
    static func board(_ units: [Components.Schemas.Unit], names: Names = .bundled) -> [Rig] {
        units.filter { !$0.incidentIds.isEmpty || $0.board == "main" && $0.name.wholeMatch(of: /DPT\d+/) == nil }.map { Rig($0, names: names) }
    }
}
