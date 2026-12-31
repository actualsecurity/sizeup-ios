import Foundation
import HTTPTypes
import OpenAPIRuntime
import OpenAPIURLSession
import SizeUpAPI

/// Why the hub gave no answer, in terms of what the person can do about it.
public enum HubFailure: Error, Hashable, Sendable {
    case signInNeeded
    /// The account was turned off.
    case accountInactive
    /// This person's role doesn't reach that far.
    case notAllowed
    /// The person has as many phones signed in as the hub allows.
    case tooManyPhones
    /// The hub no longer speaks with this version of the app.
    case updateNeeded
    /// Not unlocked since it started, so the sign-in can't be read yet.
    case phoneLocked
    case noSuchCall
    /// This hub doesn't offer that.
    case notServed
    /// Up, but not answering now (a deploy, or too much at once).
    case busy
    /// No network, or no hub at that address.
    case unreachable
    /// An answer this version of the app can't read.
    case unexpected
}

/// Everything the app reads from the hub. All it can change there is what the person says of themselves (`send`) and
/// which alerts this phone gets.
public struct HubClient: Sendable {
    public struct Board: Sendable {
        public let calls: [SizeUp]
        /// The most pressing first. Without those the console keeps quiet about: a service the department doesn't list.
        public let alarms: [Alarm]
        public let units: [Rig]
        public let asOf: Date
        /// Nil for a person tied to no rig and sharing none they picked, and from a hub without rigs.
        public var myRig: MyRig? = nil
        /// The hub said something of the rig that can't be read: what was known of it stays.
        public var isMyRigUnread = false
        /// Nil for a person who isn't asked whether to share.
        public var rigSharing: RigConsent? = nil
        /// Nil where the hub asks no new wording of this person, and from a hub from before.
        public var sharingWording: SharingWording? = nil
        /// Nil from a hub that doesn't say who is dispatching.
        public var dispatching: Dispatching? = nil
        /// The hub said who is, and that can't be read: what was known stays.
        public var isDispatchingUnread = false
        /// Nil from a hub that has none, or couldn't read them this time: what was known stays.
        public var heardAlerts: HeardAlerts? = nil
    }

    let api: Client
    let hub: URL, credential: any Credential, session: URLSession
    /// For documents (Documents.swift): a page may be 20 seconds being drawn before a byte of it comes.
    let documents: any ClientTransport
    /// Heard with each list of calls; shared by the copies of this client.
    let clock = HubClock()

    public init(hub: URL, credential: any Credential, session: URLSession = .hub) {
        self.init(hub: hub, credential: credential, transport: URLSessionTransport(configuration: .init(session: session)), session: session,
                  documents: URLSessionTransport(configuration: .init(session: session.patient())))
    }

    init(hub: URL, credential: any Credential, transport: any ClientTransport, session: URLSession = .hub,
         documents: (any ClientTransport)? = nil) {
        (self.hub, self.credential, self.session) = (hub, credential, session)
        self.documents = documents ?? transport
        api = Client(serverURL: hub, transport: transport, middlewares: [BearerToken(credential: credential)])
    }

    /// The call with everything known about its building.
    public func sizeUp(_ id: String) async throws(HubFailure) -> SizeUp {
        let answer = try await reaching { try await api.getIncident(path: .init(id: id)) }
        switch answer {
        case .ok(let ok): return SizeUp(try reading { try ok.body.json })
        case .unauthorized: throw .signInNeeded
        case .notFound: throw .noSuchCall
        case .serviceUnavailable: throw .busy
        case .notModified: throw .unexpected
        case .default(let status, _): throw HubFailure(status: status)
        }
    }

    /// What is around the call: water, the building, earlier calls there. It changes rarely: no need to ask as often as for the call itself.
    public func surroundings(_ id: String) async throws(HubFailure) -> Surroundings {
        let answer = try await reaching { try await api.getSizeUp(path: .init(id: id)) }
        switch answer {
        case .ok(let ok): return Surroundings(try reading { try ok.body.json })
        case .unauthorized: throw .signInNeeded
        case .notFound: throw .noSuchCall
        case .serviceUnavailable: throw .busy
        case .notModified: throw .unexpected
        case .default(let status, _): throw HubFailure(status: status)
        }
    }

    /// The open calls, newest first. Their facts are empty: `sizeUp` has them.
    public func board() async throws(HubFailure) -> Board {
        // (the token first: a renewal's time must not be counted into the difference between the clocks)
        _ = try await credential.token(insteadOf: nil)
        let asked = Date.now
        let answer = try await reaching { try await api.getSnapshot() }
        switch answer {
        case .ok(let ok):
            let snapshot = try reading { try ok.body.json }
            clock.heard(snapshot.serverTime, asked: asked, answered: .now)
            // (each row is read by itself: Lenient.swift)
            let rows: [Components.Schemas.Unit] = snapshot.units.compactMap { $0.read() }
            let myRig: Components.Schemas.MyRig? = snapshot.myRig?.read()
            var mine = myRig.map(MyRig.init)
            mine?.calls = rows.first { $0.id == myRig?.unitId }.map { Set($0.incidentIds) }
            let units = Rig.board(rows)
            mine?.isOut = switch units.first(where: { $0.id == myRig?.unitId })?.state {
            case .onCall(let progress)?: progress == .responding || progress == .onScene
            case nil: nil
            default: false
            }
            let alarms = snapshot.alarms.enumerated().compactMap { Components.Schemas.Alarm.board($1, at: $0) }
            let sharing: String? = snapshot.rigSharing?.read()
            let dispatching: Components.Schemas.Dispatching? = snapshot.dispatching?.read()
            let wording: WordingRow? = snapshot.sharingWording?.read()
            return Board(calls: snapshot.incidents.enumerated().compactMap { SizeUp.board($1, at: $0, asOf: snapshot.serverTime) },
                         alarms: Alarm.inOrder(alarms.filter { !$0.quiet }.map(Alarm.init)),
                         units: units,
                         asOf: Date(timeIntervalSince1970: snapshot.serverTime),
                         myRig: mine,
                         isMyRigUnread: snapshot.myRig != nil && myRig == nil,
                         rigSharing: sharing.map { RigConsent(rawValue: $0) ?? .off },
                         sharingWording: wording.map { SharingWording(asks: $0.asks, has: $0.has) },
                         dispatching: dispatching.flatMap { Dispatching(mode: $0.mode, label: $0.label, since: $0.since) },
                         isDispatchingUnread: snapshot.dispatching != nil && dispatching == nil,
                         heardAlerts: snapshot.prealerts.map {
                             HeardAlerts(items: $0.compactMap { row -> Components.Schemas.Prealert? in row.read() }.map(HeardAlert.init),
                                         asOf: Date(timeIntervalSince1970: snapshot.serverTime))
                         })
        case .unauthorized: throw .signInNeeded
        case .serviceUnavailable: throw .busy
        case .notModified: throw .unexpected
        case .default(let status, _): throw HubFailure(status: status)
        }
    }

    /// Sends my rig's place. The answer says whether to go on.
    public func send(_ fix: RigFix, age: TimeInterval) async throws(HubFailure) -> RigReply {
        let one = Components.Schemas.RigFix(lat: fix.latitude, lon: fix.longitude, ageS: age, heading: fix.heading < 0 ? nil : fix.heading,
                                            speed: fix.speed < 0 ? nil : min(fix.speed, 100), accuracy: fix.accuracy)
        let answer = try await reaching { try await api.putMyRigPosition(body: .json(.init(fixes: [one]))) }
        switch answer {
        case .ok(let ok):
            let said = try reading { try ok.body.json }
            var reply = RigReply(share: said.share, reason: said.reason ?? "", kept: said.kept,
                                 phase: said.phase.flatMap(RigPhase.init), asks: said.ask ?? false, isYesKept: said.yesKept ?? false,
                                 rigCall: said.incidentId)
            reply.ownCar = said.ownCar.flatMap(RigPhase.init)
            (reply.unitID, reply.asOf) = (said.unitId, Date(timeIntervalSince1970: said.serverTime))
            return reply
        case .unauthorized: throw .signInNeeded
        case .forbidden: throw .notAllowed
        case .notFound: throw .notServed
        case .tooManyRequests, .serviceUnavailable: throw .busy
        case .badRequest: throw .unexpected
        case .default(let status, _): throw HubFailure(status: status)
        }
    }

    /// The person's tap: this phone stands in for their rig, or isn't in it.
    public func rigPhone(inRig: Bool) async throws(HubFailure) -> (rig: MyRig?, asOf: Date) {
        let answer = try await reaching { try await api.putMyRigPhone(body: .json(.init(inRig: inRig))) }
        switch answer {
        case .ok(let ok):
            let said = try reading { try ok.body.json }
            return (said.myRig.map(MyRig.init), Date(timeIntervalSince1970: said.serverTime))
        case .unauthorized: throw .signInNeeded
        case .forbidden: throw .notAllowed
        case .notFound: throw .notServed
        case .tooManyRequests, .serviceUnavailable: throw .busy
        case .badRequest: throw .unexpected
        case .default(let status, _): throw HubFailure(status: status)
        }
    }

    /// The person's yes or no to sharing their location while responding to a rig they picked.
    /// `version`: the wording it was said to. A hub from before refuses the field, and is told without it.
    public func rigSharing(_ on: Bool, version: Int? = nil) async throws(HubFailure) -> (consent: RigConsent?, rig: MyRig?, asOf: Date) {
        var answer = try await reaching { try await api.putMyRigSharing(body: .json(.init(on: on, version: version))) }
        if version != nil, case .badRequest = answer {
            answer = try await reaching { try await api.putMyRigSharing(body: .json(.init(on: on))) }
        }
        switch answer {
        case .ok(let ok):
            let said = try reading { try ok.body.json }
            return (said.rigSharing.map { RigConsent(rawValue: $0) ?? .off }, said.myRig.map(MyRig.init),
                    Date(timeIntervalSince1970: said.serverTime))
        case .unauthorized: throw .signInNeeded
        case .forbidden: throw .notAllowed
        case .notFound: throw .notServed
        case .tooManyRequests, .serviceUnavailable: throw .busy
        case .badRequest: throw .unexpected
        case .default(let status, _): throw HubFailure(status: status)
        }
    }

    /// The person's tap: no phone of theirs stands in for their rig (the one that did, whichever it was).
    public func removeRigPhone() async throws(HubFailure) -> (rig: MyRig?, asOf: Date) {
        let answer = try await reaching { try await api.deleteMyRigPhone() }
        switch answer {
        case .ok(let ok):
            let said = try reading { try ok.body.json }
            return (said.myRig.map(MyRig.init), Date(timeIntervalSince1970: said.serverTime))
        case .unauthorized: throw .signInNeeded
        case .forbidden: throw .notAllowed
        case .notFound: throw .notServed
        case .tooManyRequests, .serviceUnavailable: throw .busy
        case .default(let status, _): throw status == 405 ? .notServed : HubFailure(status: status)
        }
    }

    /// Where each unit is now. Nil when nothing has moved since the answer marked `since`.
    public func rigs(since: String?) async throws(HubFailure) -> (places: [RigPlace], people: [RigPerson], mark: String?)? {
        let answer = try await reaching { try await api.getRigPlaces(headers: .init(ifNoneMatch: since)) }
        switch answer {
        case .ok(let ok):
            let said = try reading { try ok.body.json }
            return (said.items.map(RigPlace.init), (said.people ?? []).compactMap(RigPerson.init), ok.headers.eTag)
        case .notModified: return nil
        case .unauthorized: throw .signInNeeded
        case .forbidden: throw .notAllowed
        case .notFound: throw .notServed
        case .tooManyRequests, .serviceUnavailable: throw .busy
        case .default(let status, _): throw HubFailure(status: status)
        }
    }

    /// Who has answered for a call. `notServed` also when the hub doesn't know the call.
    public func coming(to call: String) async throws(HubFailure) -> Coming {
        let answer = try await reaching { try await api.getResponders(path: .init(id: call)) }
        switch answer {
        case .ok(let ok): return Coming(try reading { try ok.body.json })
        case .unauthorized: throw .signInNeeded
        case .forbidden: throw .notAllowed
        case .notFound: throw .notServed
        case .tooManyRequests, .serviceUnavailable: throw .busy
        case .notModified: throw .unexpected
        case .default(let status, _): throw HubFailure(status: status)
        }
    }

    public func roster() async throws(HubFailure) -> Roster {
        let answer = try await reaching { try await api.getDuty() }
        switch answer {
        case .ok(let ok): return Roster(try reading { try ok.body.json })
        case .unauthorized: throw .signInNeeded
        case .forbidden: throw .notAllowed
        case .notFound: throw .notServed
        case .tooManyRequests, .serviceUnavailable: throw .busy
        case .notModified: throw .unexpected
        case .default(let status, _): throw HubFailure(status: status)
        }
    }

    public struct Reply: Sendable {
        public enum Standing: Sendable { case answer(Answer?), duty(MyDuty) }
        public let outcome: Outbox.Outcome
        /// The highest count the hub has from this phone.
        public let last: Int?
        /// What the hub has now of the person's own, whatever became of the change.
        public let standing: Standing?
        /// The rig an answer had this phone share for, and the hub's time of saying it.
        public var rig: (MyRig, Date)? = nil
    }

    /// Tells the hub what the person said. Throws when it can't be told whether the hub has it: send it again.
    public func send(_ change: Outbox.Change) async throws(HubFailure) -> Reply {
        let age = min(change.tap.age(at: .now), Outbox.limit)
        switch change.statement {
        case .acknowledge(let call):
            let body = Components.Schemas.AcknowledgementWrite(seq: change.count, ageS: age)
            switch try await reaching({ try await api.putMyAcknowledgement(path: .init(id: call), body: .json(body)) }) {
            case .ok(let ok):
                let said = try reading { try ok.body.json }
                return Reply(outcome: .taken(at: Date(timeIntervalSince1970: said.at)), last: said.lastSeq, standing: nil)
            case .conflict(let conflict):
                let why = try reading { try conflict.body.json.error.code }
                return Reply(outcome: why == "not_notice" ? .notANotice : why == "call_closed" ? .closed : .refused, last: nil, standing: nil)
            case .badRequest, .notFound: return Reply(outcome: .refused, last: nil, standing: nil)
            case .unauthorized: throw .signInNeeded
            case .forbidden: throw .notAllowed
            case .tooManyRequests, .serviceUnavailable: throw .busy
            // (the count is shared with the answers, and may be behind here too)
            case .default(422, _): return Reply(outcome: .countUsed, last: nil, standing: nil)
            case .default(let status, _): throw HubFailure(status: status)
            }
        case .answer, .withdraw:
            let call: String
            let body: Components.Schemas.ResponseWrite
            if case .answer(let answer, let of, let getting) = change.statement {
                var write = Components.Schemas.ResponseWrite(answer, getting: getting, seq: change.count, age: age)
                write.auto = change.isAuto
                (call, body) = (of, write)
            } else if case .withdraw(let of) = change.statement {
                (call, body) = (of, .init(status: .withdrawn, seq: change.count, ageS: age))
            } else { throw .unexpected }
            switch try await reaching({ try await api.putMyResponse(path: .init(id: call), body: .json(body)) }) {
            case .ok(let ok):
                let said = try reading { try ok.body.json }
                var reply = Reply(result: said.result, at: said.current?.updatedAt, now: said.serverTime, last: said.lastSeq, standing: .answer(said.current.map(Answer.init)))
                reply.rig = said.myRig.map { (MyRig($0), Date(timeIntervalSince1970: said.serverTime)) }
                return reply
            case .badRequest, .notFound: return Reply(outcome: .refused, last: nil, standing: nil)
            case .conflict(let refusal):
                let isNotTaken = (try? refusal.body.json.error.code) == "auto_not_allowed"
                return Reply(outcome: isNotTaken ? .notTaken : .closed, last: nil, standing: nil)
            case .unprocessableContent: return Reply(outcome: .countUsed, last: nil, standing: nil)
            case .unauthorized: throw .signInNeeded
            case .forbidden: throw .notAllowed
            case .tooManyRequests, .serviceUnavailable: throw .busy
            case .default(let status, _): throw HubFailure(status: status)
            }
        case .duty(let isOn, let until, let place):
            let body = Components.Schemas.DutyWrite(on: isOn, until: isOn ? until?.timeIntervalSince1970 : nil, place: isOn ? place : nil, seq: change.count, ageS: age)
            switch try await reaching({ try await api.putMyDuty(body: .json(body)) }) {
            case .ok(let ok):
                let said = try reading { try ok.body.json }
                return Reply(result: said.result, at: said.current.updatedAt, now: said.serverTime, last: said.lastSeq, standing: .duty(MyDuty(said.current)))
            case .badRequest, .notFound: return Reply(outcome: .refused, last: nil, standing: nil)
            case .unprocessableContent: return Reply(outcome: .countUsed, last: nil, standing: nil)
            case .unauthorized: throw .signInNeeded
            case .forbidden: throw .notAllowed
            case .tooManyRequests, .serviceUnavailable: throw .busy
            case .default(let status, _): throw HubFailure(status: status)
            }
        }
    }

    // MARK: alerts

    public func register(_ phone: AlertPhone) async throws(HubFailure) -> AlertStanding {
        let body = Components.Schemas.PushRegistration(token: phone.token.map { String(format: "%02x", $0) }.joined(), environment: phone.isSandbox ? .sandbox : .production,
                                                       notifications: .init(rawValue: phone.permission.rawValue)!, critical: .init(rawValue: phone.critical.rawValue)!)
        switch try await reaching({ try await api.putMyPush(body: .json(body)) }) {
        case .ok(let ok): return AlertStanding(try reading { try ok.body.json })
        case .unauthorized: throw .signInNeeded
        case .forbidden: throw .notAllowed
        case .notFound: throw .notServed
        case .tooManyRequests, .serviceUnavailable, .badGateway: throw .busy
        case .badRequest, .conflict, .contentTooLarge: throw .unexpected
        case .default(let status, _): throw HubFailure(status: status)
        }
    }

    public func alertStanding() async throws(HubFailure) -> AlertStanding {
        switch try await reaching({ try await api.getMyPush() }) {
        case .ok(let ok): return AlertStanding(try reading { try ok.body.json })
        case .unauthorized: throw .signInNeeded
        case .forbidden: throw .notAllowed
        case .notFound: throw .notServed
        case .tooManyRequests, .serviceUnavailable: throw .busy
        case .default(let status, _): throw HubFailure(status: status)
        }
    }

    public func choose(_ choices: AlertChoices) async throws(HubFailure) -> AlertStanding {
        switch try await reaching({ try await api.putMyPushChoices(body: .json(choices.toSend)) }) {
        case .ok(let ok): return AlertStanding(try reading { try ok.body.json })
        case .unauthorized: throw .signInNeeded
        case .forbidden: throw .notAllowed
        case .notFound: throw .notServed
        case .tooManyRequests, .serviceUnavailable: throw .busy
        case .badRequest: throw .unexpected
        case .default(let status, _): throw HubFailure(status: status)
        }
    }

    public func testAlert(_ level: AlertChoices.Level, key: String) async throws(HubFailure) -> AlertTest {
        switch try await reaching({ try await api.putMyPushTest(path: .init(key: key), body: .json(.init(level: level == .critical ? .critical : .ordinary))) }) {
        case .ok(let ok):
            return switch try reading({ try ok.body.json.state }) {
            case "queued": .onItsWay
            case "accepted": .handedOver
            default: .failed
            }
        case .unauthorized: throw .signInNeeded
        case .forbidden: throw .notAllowed
        case .notFound: throw .notServed
        case .tooManyRequests, .serviceUnavailable: throw .busy
        case .badRequest, .conflict: throw .unexpected
        case .default(let status, _): throw HubFailure(status: status)
        }
    }

    // MARK: radio recordings

    /// Whether the hub takes answers an automation sends.
    public func takesAutoAnswers() async throws(HubFailure) -> Bool {
        switch try await reaching({ try await api.getMeta() }) {
        case .ok(let ok): return try reading { try ok.body.json }.features.additionalProperties["auto_answers"] == true
        case .default(let status, _): throw HubFailure(status: status)
        }
    }

    /// Whether the hub tells whose phone is the rig by the signs (#1482).
    public func tellsRigBySigns() async throws(HubFailure) -> Bool {
        switch try await reaching({ try await api.getMeta() }) {
        case .ok(let ok): return try reading { try ok.body.json }.features.additionalProperties["rig_signs"] == true
        case .default(let status, _): throw HubFailure(status: status)
        }
    }

    /// Whether the hub hands them out.
    public func servesRecordings() async throws(HubFailure) -> Bool {
        switch try await reaching({ try await api.getMeta() }) {
        case .ok(let ok): return try reading { try ok.body.json }.features.additionalProperties["media"] == true
        case .default(let status, _): throw HubFailure(status: status)
        }
    }

    /// A recording's sound, as a WAV file of half the usual size. It is kept in memory only. `notServed`: the hub has
    /// none (any more).
    public func recording(_ id: String) async throws(HubFailure) -> Data {
        let answer = try await reaching { try await api.getClipAudio(path: .init(id: id), query: .init(format: .mulaw)) }
        let body: HTTPBody
        switch answer {
        case .ok(let ok): body = try reading { try ok.body.audioWav }
        case .unauthorized: throw .signInNeeded
        case .forbidden: throw .notAllowed
        case .notFound: throw .notServed
        case .tooManyRequests, .serviceUnavailable: throw .busy
        // (a whole file is asked for, and none is held: neither part nor "unchanged" can come)
        case .partialContent, .notModified, .rangeNotSatisfiable: throw .unexpected
        case .default(let status, _): throw HubFailure(status: status)
        }
        // (a transmission is seconds long: 16 MB is half an hour)
        do { return try await Data(collecting: body, upTo: 16 << 20) } catch { throw .unreachable }
    }

    /// The person's id as others see them; nil when the hub doesn't keep acknowledgements.
    public func person() async throws(HubFailure) -> String? {
        switch try await reaching({ try await api.getMe() }) {
        case .ok(let ok): return try reading { try ok.body.json.personId }
        case .default(let status, _): throw HubFailure(status: status)
        }
    }

    public func isAdmin() async throws(HubFailure) -> Bool {
        switch try await reaching({ try await api.getMe() }) {
        case .ok(let ok): return ["app_admin", "platform_admin"].contains(try reading { try ok.body.json.role })
        case .default(let status, _): throw HubFailure(status: status)
        }
    }

    func reaching<T>(_ call: () async throws -> T) async throws(HubFailure) -> T {
        do { return try await call() } catch let error as ClientError {
            if let failure = error.underlyingError as? HubFailure { throw failure }
            if error.underlyingError is URLError { throw .unreachable }
            // (a page of what stands before the hub, while the hub itself is starting)
            throw (error.response?.status.code ?? 0) >= 500 ? .busy : .unexpected
        } catch { throw .unexpected }
    }

    func reading<T>(_ body: () throws -> T) throws(HubFailure) -> T {
        do { return try body() } catch { throw .unexpected }
    }
}

private extension HubClient.Reply {
    init(result: String, at time: Double?, now: Double, last: Int?, standing: Standing) {
        let time = time.map(Date.init(timeIntervalSince1970:))
        let isTaken = result == "applied" || result == "unchanged"
        self.init(outcome: isTaken ? .taken(at: time) : .other(at: time, now: Date(timeIntervalSince1970: now)), last: last, standing: standing)
    }
}

extension HubFailure {
    init(status: Int) {
        self = switch status {
        case 401: .signInNeeded
        case 429, 503: .busy
        default: .unexpected
        }
    }
}

extension URLSession {
    /// How long a request for a document may wait for its next bytes.
    static let documentTimeout: TimeInterval = 45

    /// This session, waiting longer.
    func patient(_ timeout: TimeInterval = URLSession.documentTimeout) -> URLSession {
        let configuration = self.configuration
        configuration.timeoutIntervalForRequest = timeout
        return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    /// Nothing about a call is written to the phone's disk, and a dead connection is given up on quickly.
    public static let hub: URLSession = {
        func set(_ key: String) -> String { Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "" }
        return hub(pass: DoorPass(id: set("SizeupDoorID"), secret: set("SizeupDoorSecret")))
    }()

    static func hub(pass: DoorPass?) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.waitsForConnectivity = false
        configuration.httpCookieStorage = nil
        // (an ephemeral session still keeps answers in memory, and the hub lets a recording be kept for a day: it could
        // then be had again after a sign-out, without the hub being asked)
        configuration.urlCache = nil
        configuration.httpAdditionalHeaders = pass?.headers
        return URLSession(configuration: configuration, delegate: StaysHere(), delegateQueue: nil)
    }
}

/// What lets a request of this app past the door in front of the hub (a Cloudflare Access service token), so that nothing
/// from anywhere else gets as far as the hub. The same in every copy of the app: it says which app it is, never who.
/// Whoever is using it is for the hub to ask, with their own sign-in.
struct DoorPass {
    let headers: [String: String]

    /// Nil without both: a local hub has no door.
    init?(id: String, secret: String) {
        guard !id.isEmpty, !secret.isEmpty else { return nil }
        headers = ["CF-Access-Client-Id": id, "CF-Access-Client-Secret": secret]
    }
}

/// The hub never sends the app elsewhere. Following whoever does would hand them the pass.
private final class StaysHere: NSObject, URLSessionTaskDelegate {
    func urlSession(_: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse, newRequest _: URLRequest) async -> URLRequest? { nil }
}

/// A token that never changes: the made-up device of a local hub.
public struct FixedToken: Credential {
    let token: String
    public init(_ token: String) { self.token = token }
    public func token(insteadOf refused: RefusedToken?) throws(HubFailure) -> String {
        if refused != nil { throw .signInNeeded }
        return token
    }
}

/// Every request's token, and what the hub says of it.
struct BearerToken: ClientMiddleware {
    let credential: any Credential

    private struct Refusal: Decodable {
        struct Error: Decodable { let code: String }
        let error: Error
    }

    func intercept(_ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String,
                   next: (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        var request = request
        let token = try await credential.token(insteadOf: nil)
        request.headerFields[.authorization] = "Bearer \(token)"
        // (the generated client writes it as in an address, %22 for a quote, and the hub then never knows its own mark)
        if let mark = request.headerFields[.ifNoneMatch]?.removingPercentEncoding { request.headerFields[.ifNoneMatch] = mark }
        let answer = try await next(request, body, baseURL)
        if [429, 503].contains(answer.0.status.code) { RetryNote.current?.seconds = answer.0.headerFields[.retryAfter].flatMap(TimeInterval.init) }
        guard let code = try await refusal(answer) else { return answer }
        // Ended early, by this phone's clock or the hub's: once more with a new one.
        let new = try await credential.token(insteadOf: RefusedToken(token: token, isRevoked: code == "device_revoked" || code == "user_inactive"))
        guard body.map({ $0.iterationBehavior == .multiple }) ?? true else { throw HubFailure.busy }
        request.headerFields[.authorization] = "Bearer \(new)"
        let second = try await next(request, body, baseURL)
        if try await refusal(second) != nil { throw HubFailure.unexpected }
        return second
    }

    /// Nil when the token was good. A 403 is the hub's own only with its code: a page of something in between has none.
    private func refusal(_ answer: (HTTPResponse, HTTPBody?)) async throws -> String? {
        let status = answer.0.status.code
        guard status == 401 || status == 403 else { return nil }
        var data = Data()
        if let body = answer.1 { data = (try? await Data(collecting: body, upTo: 65536)) ?? Data() }
        let code = (try? JSONDecoder().decode(Refusal.self, from: data))?.error.code
        if status == 401 { return code ?? "" }
        throw switch code {
        case "user_inactive": HubFailure.accountInactive
        case nil: HubFailure.unexpected
        default: HubFailure.notAllowed
        }
    }
}

/// The snapshot's `sharing_wording`, read by itself: a shape this version can't read takes nothing with it.
private struct WordingRow: Decodable {
    let asks, has: Int
}

extension MyRig {
    init(_ rig: Components.Schemas.MyRig) {
        self.init(unit: rig.name, isShared: rig.share, isThisPhone: rig.thisPhone, reason: rig.reason ?? "")
        (isChoice, phase, asks, place) = (rig.by == "choice", rig.phase.flatMap(RigPhase.init), rig.ask ?? false, rig.place?.name)
        (call, isYesKept, unitID) = (rig.incidentId, rig.yesKept ?? false, rig.unitId)
        (isSharingOwnCar, ownCar) = (rig.sharingOwnCar ?? false, rig.ownCar.flatMap(RigPhase.init))
        isLeftBehind = rig.leftBehind ?? false
    }
}
