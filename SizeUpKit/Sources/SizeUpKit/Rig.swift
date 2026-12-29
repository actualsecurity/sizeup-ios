import Foundation
import SizeUpAPI

/// A unit's status as it is said: out of service is "OOS" on screen, as on the map, and VoiceOver reads the words.
public enum StatusWords {
    public static func isOut(_ status: String) -> Bool { status == "Out of service" || status == "OOS" }
    public static func shown(_ status: String) -> String { isOut(status) ? "OOS" : status }
    public static func spoken(_ status: String) -> String { isOut(status) ? "Out of service" : status }
}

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
    /// Who there is for it. Nil: nothing is known, or it has left.
    public var manning: Manning?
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
        manning = unit.manning.flatMap(Manning.init)
        id = unit.id
        isOurs = unit.board == "main" && unit.name.wholeMatch(of: /DPT\d+/) == nil
        name = unit.name
        title = unit.title
        kind = unit.kind
        status = unit.status.isEmpty ? "Status not known" : names.status(unit.status, unit.statusName)
        since = unit.statusAt.map(Date.init(timeIntervalSince1970:))
        reason = unit.outOfService
        isSpare = unit.spare
        callIDs = unit.incidentIds
        // On a call first: a unit marked out of service while it is on one is still there.
        let role = names.role(unit.status, unit.statusRole)
        state = if !unit.incidentIds.isEmpty { .onCall(Names.progress(role: role)) }
            else if !unit.outOfService.isEmpty || role == "oos" { .outOfService }
            else if role == "free" && !Self.notReady.contains(unit.status) { .available }
            else { .other }
    }

    /// Statuses that free a unit from its call without saying it can go: failed to respond, not responding, cancelled.
    /// The hub gives them the role of a free unit, so they can only be told apart by their codes.
    private static let notReady: Set = ["FR", "NR", "CN", "CE"]

    /// Those worth a responder's time: ours, and anyone's on a call. The hub's own order is kept. "DPT" and a number is
    /// not a rig: it stands for a department until that names one.
    static func board(_ units: [Components.Schemas.Unit], names: Names = .bundled) -> [Rig] {
        units.filter { !$0.incidentIds.isEmpty || $0.board == "main" && $0.name.wholeMatch(of: /DPT\d+/) == nil }.map { Rig($0, names: names) }
    }
}
