import Foundation
import SizeUpAPI

/// One warning that a call is coming: the station phone ringing, the incoming-page button, or both.
public struct PreAlert: Hashable, Sendable, Identifiable {
    /// An unknown one reads as over.
    public enum Status: Sendable { case open, callIsIn, canceled, dismissed, noCall }
    /// What became of the messages to members' phones. Nothing ever says they arrived.
    public enum Phones: Hashable, Sendable { case sending(Int?), sent(Int?), notSent }

    public let id: String
    public let status: Status
    public let at: Date
    public let phoneRang: Bool
    /// Who pressed the button and hasn't withdrawn; "" when the hub has no name for them.
    public let by: String?
    public let pressedAt: Date?
    public let callID, callNumber: String?
    /// The key of this person's own press on it, from whichever phone.
    public let myKey: String?
    public let phones: Phones

    init(_ page: Components.Schemas.IncomingPage) {
        id = page.id
        status = switch page.status {
        case "open": .open
        case "matched": .callIsIn
        case "cancelled": .canceled
        case "dismissed": .dismissed
        default: .noCall
        }
        at = Date(timeIntervalSince1970: page.at)
        phoneRang = page.sources.contains { $0.kind == "phone" }
        let press = page.sources.first { $0.kind == "button" && $0.cancelledAt == nil }
        by = press.map { $0.by?.name ?? "" }
        pressedAt = press.map { Date(timeIntervalSince1970: $0.at) }
        (callID, callNumber, myKey) = (page.incidentId, page.incidentNumber, page.myKey)
        phones = switch page.delivery.state {
        case "queued": .sending(page.delivery.phones)
        case "handed_off": .sent(page.delivery.phones)
        default: .notSent
        }
    }

    /// This person's own press, still standing on a warning that is still open.
    public var isMineAndOpen: Bool { status == .open && myKey != nil && by != nil }
}

public struct IncomingList: Sendable {
    /// Newest first: the open ones and those just ended.
    public let items: [PreAlert]
    /// The person holds the permission to send.
    public let canSend: Bool
    /// After a cancel a press raises nothing for this long, from when the list was read.
    public let wait: TimeInterval
}

public struct PressAnswer: Sendable {
    public enum Result: Sendable {
        /// The hub has it.
        case raised
        case alreadyRaised
        /// Just canceled: nothing was raised.
        case coolingDown(TimeInterval)
        /// It didn't get there in time and nothing was raised, or the hub will never take it.
        case tooLate, refused
    }
    public let result: Result
    public let page: PreAlert?
}

public struct CancelAnswer: Sendable {
    public enum Result: Sendable {
        case canceled
        /// The station phone rang too, so the warning stays open.
        case withdrawn
        case alreadyOver
        /// The hub has no page from this press, and now never will.
        case neverSent
    }
    public let result: Result
    public let page: PreAlert?
}

extension HubClient {
    public func incoming() async throws(HubFailure) -> IncomingList {
        switch try await reaching({ try await api.getIncomingPages() }) {
        case .ok(let ok):
            let list = try reading { try ok.body.json }
            return IncomingList(items: list.items.map(PreAlert.init), canSend: list.canRaise,
                                wait: list.cooldownUntil.map { max(0, $0 - list.serverTime) } ?? 0)
        case .unauthorized: throw .signInNeeded
        case .forbidden: throw .notAllowed
        case .notFound: throw .notServed
        case .tooManyRequests, .serviceUnavailable: throw .busy
        case .notModified: throw .unexpected
        case .default(let status, _): throw HubFailure(status: status)
        }
    }

    /// Throws when it can't be told whether the hub has it: ask again with the same key.
    public func press(key: String, age: TimeInterval, isAnotherCall: Bool) async throws(HubFailure) -> PressAnswer {
        let body = Components.Schemas.IncomingPageRaise(ageS: age, anotherCall: isAnotherCall)
        switch try await reaching({ try await api.putMyIncomingPage(path: .init(key: key), body: .json(body)) }) {
        case .ok(let ok):
            let said = try reading { try ok.body.json }
            let result: PressAnswer.Result = switch said.result {
            case "raised", "joined": said.acceptedAt == nil ? .refused : .raised
            case "already_raised": .alreadyRaised
            case "cooling_down": .coolingDown(TimeInterval(said.retryAfterS ?? 0))
            default: .refused
            }
            return PressAnswer(result: result, page: said.page.map(PreAlert.init))
        case .conflict: return PressAnswer(result: .tooLate, page: nil)
        case .badRequest: return PressAnswer(result: .refused, page: nil)
        case .unauthorized: throw .signInNeeded
        case .forbidden: throw .notAllowed
        case .notFound: throw .notServed
        case .tooManyRequests, .serviceUnavailable: throw .busy
        case .default(let status, _): throw HubFailure(status: status)
        }
    }

    public func cancelPress(key: String) async throws(HubFailure) -> CancelAnswer {
        switch try await reaching({ try await api.putMyIncomingPageCancellation(path: .init(key: key)) }) {
        case .ok(let ok):
            let said = try reading { try ok.body.json }
            let result: CancelAnswer.Result = switch said.result {
            case "cancelled": .canceled
            case "withdrawn": .withdrawn
            case "not_raised": .neverSent
            default: .alreadyOver
            }
            return CancelAnswer(result: result, page: said.page.map(PreAlert.init))
        case .unauthorized: throw .signInNeeded
        case .forbidden: throw .notAllowed
        case .notFound: throw .notServed
        case .tooManyRequests, .serviceUnavailable: throw .busy
        case .badRequest: throw .unexpected
        case .default(let status, _): throw HubFailure(status: status)
        }
    }
}
