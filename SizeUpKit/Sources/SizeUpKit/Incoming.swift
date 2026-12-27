import Foundation
import SizeUpAPI

/// What the sender says the call may be: one of the hub's types, and a few words of their own. Either may be missing.
public struct CallDetails: Codable, Hashable, Sendable {
    /// The hub cuts a longer note.
    public static let longestNote = 200
    /// The code of a `CallType`.
    public var type: String?
    public var note: String

    public init(type: String? = nil, note: String = "") { (self.type, self.note) = (type, note) }

    public var isEmpty: Bool { type == nil && note.isEmpty }

    /// The note on one line and no longer than the hub keeps.
    public var tidy: CallDetails {
        let line = note.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return CallDetails(type: type, note: String(String.UnicodeScalarView(line.unicodeScalars.prefix(Self.longestNote))))
    }
}

public struct CallType: Hashable, Sendable, Identifiable {
    public let code, name: String
    public var id: String { code }
}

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
    /// When it ends if no call comes; when the press was withdrawn. Both by the hub's clock.
    public let expires: Date
    public let canceledAt: Date?
    /// Who sent the page, also once canceled; nil when none was sent.
    public let sender: String?
    public let callID, callNumber: String?
    /// The key of this person's own press on it, from whichever phone.
    public let myKey: String?
    public let phones: Phones
    /// What the sender says it may be, unconfirmed; empty when nothing.
    public let details: CallDetails
    /// The type as the department names it.
    public let typeName: String?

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
        expires = Date(timeIntervalSince1970: page.expiresAt)
        let button = page.sources.first { $0.kind == "button" }
        canceledAt = button?.cancelledAt.map { Date(timeIntervalSince1970: $0) }
        sender = button.map { $0.by?.name ?? "" }
        (callID, callNumber, myKey) = (page.incidentId, page.incidentNumber, page.myKey)
        phones = switch page.delivery.state {
        case "queued": .sending(page.delivery.phones)
        case "handed_off": .sent(page.delivery.phones)
        default: .notSent
        }
        details = CallDetails(type: page.details?._type, note: page.details?.note ?? "")
        typeName = page.details?.typeName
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
    /// What a sender may say it is, the usual ones first. Empty: this hub takes no details.
    public let types: [CallType]
    /// The hub's time of saying this, and this phone's own count from when it was heard (which no clock setting moves).
    public let asOf: Date
    public var heard = ContinuousClock.now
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

public struct DetailsAnswer: Sendable {
    public enum Result: Sendable {
        case saved
        /// The warning ended first: nothing changed.
        case over
        case notSaved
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
                                wait: list.cooldownUntil.map { max(0, $0 - list.serverTime) } ?? 0,
                                types: (list.types ?? []).map { CallType(code: $0.code, name: $0.name) },
                                asOf: Date(timeIntervalSince1970: list.serverTime))
        case .unauthorized: throw .signInNeeded
        case .forbidden: throw .notAllowed
        case .notFound: throw .notServed
        case .tooManyRequests, .serviceUnavailable: throw .busy
        case .notModified: throw .unexpected
        case .default(let status, _): throw HubFailure(status: status)
        }
    }

    /// Throws when it can't be told whether the hub has it: ask again with the same key.
    public func press(key: String, age: TimeInterval, isAnotherCall: Bool, details: CallDetails?) async throws(HubFailure) -> PressAnswer {
        // (a hub that takes no details refuses a press that has them: left out altogether when there are none)
        let body = Components.Schemas.IncomingPageRaise(ageS: age, anotherCall: isAnotherCall, _type: details?.type,
                                                        note: details.flatMap { $0.note.isEmpty ? nil : $0.note })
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
        // (what it may be never keeps a warning from going out: a hub gone back to an older version takes no details)
        case .badRequest where details != nil: return try await press(key: key, age: age, isAnotherCall: isAnotherCall, details: nil)
        case .badRequest: return PressAnswer(result: .refused, page: nil)
        case .unauthorized: throw .signInNeeded
        case .forbidden: throw .notAllowed
        case .notFound: throw .notServed
        case .tooManyRequests, .serviceUnavailable: throw .busy
        case .default(let status, _): throw HubFailure(status: status)
        }
    }

    /// All of what the sender says now: empty takes back what was said.
    public func describePress(key: String, details: CallDetails) async throws(HubFailure) -> DetailsAnswer {
        let body = Components.Schemas.IncomingPageDetailsWrite(_type: details.type, note: details.note)
        switch try await reaching({ try await api.putMyIncomingPageDetails(path: .init(key: key), body: .json(body)) }) {
        case .ok(let ok):
            let said = try reading { try ok.body.json }
            let result: DetailsAnswer.Result = switch said.result {
            case "saved": .saved
            case "already_ended": .over
            default: .notSaved
            }
            return DetailsAnswer(result: result, page: said.page.map(PreAlert.init))
        case .badRequest: return DetailsAnswer(result: .notSaved, page: nil)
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
