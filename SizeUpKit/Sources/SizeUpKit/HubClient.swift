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
    /// The person has as many phones signed in as the hub allows.
    case tooManyPhones
    /// The hub no longer speaks with this version of the app.
    case updateNeeded
    /// Not unlocked since it started, so the sign-in can't be read yet.
    case phoneLocked
    case noSuchCall
    /// Up, but not answering now (a deploy, or too much at once).
    case busy
    /// No network, or no hub at that address.
    case unreachable
    /// An answer this version of the app can't read.
    case unexpected
}

/// Everything the app reads from the hub. It has no way to change anything there.
public struct HubClient: Sendable {
    public struct Board: Sendable {
        public let calls: [SizeUp]
        /// The most pressing first. Without those the console keeps quiet about: a service the department doesn't list.
        public let alarms: [Alarm]
        public let units: [Rig]
        public let asOf: Date
    }

    private let api: Client

    public init(hub: URL, credential: any Credential, session: URLSession = .hub) {
        self.init(hub: hub, credential: credential, transport: URLSessionTransport(configuration: .init(session: session)))
    }

    init(hub: URL, credential: any Credential, transport: any ClientTransport) {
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
        let answer = try await reaching { try await api.getSnapshot() }
        switch answer {
        case .ok(let ok):
            let snapshot = try reading { try ok.body.json }
            return Board(calls: snapshot.incidents.map { SizeUp($0, asOf: snapshot.serverTime) },
                         alarms: Alarm.inOrder(snapshot.alarms.filter { !$0.quiet }.map(Alarm.init)),
                         units: Rig.board(snapshot.units),
                         asOf: Date(timeIntervalSince1970: snapshot.serverTime))
        case .unauthorized: throw .signInNeeded
        case .serviceUnavailable: throw .busy
        case .notModified: throw .unexpected
        case .default(let status, _): throw HubFailure(status: status)
        }
    }

    private func reaching<T>(_ call: () async throws -> T) async throws(HubFailure) -> T {
        do { return try await call() } catch let error as ClientError {
            if let failure = error.underlyingError as? HubFailure { throw failure }
            throw error.underlyingError is URLError ? .unreachable : .unexpected
        } catch { throw .unexpected }
    }

    private func reading<T>(_ body: () throws -> T) throws(HubFailure) -> T {
        do { return try body() } catch { throw .unexpected }
    }
}

extension HubFailure {
    init(status: Int) {
        self = switch status {
        case 401: .signInNeeded
        case 403: .accountInactive
        case 429, 503: .busy
        default: .unexpected
        }
    }
}

extension URLSession {
    /// Nothing about a call is written to the phone's disk, and a dead connection is given up on quickly.
    public static let hub: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.waitsForConnectivity = false
        configuration.httpCookieStorage = nil
        return URLSession(configuration: configuration)
    }()
}

/// A token that never changes: the made-up device of a local hub.
public struct FixedToken: Credential {
    let token: String
    public init(_ token: String) { self.token = token }
    public func token(insteadOf refused: String?) throws(HubFailure) -> String {
        if refused != nil { throw .signInNeeded }
        return token
    }
}

struct BearerToken: ClientMiddleware {
    let credential: any Credential

    func intercept(_ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String,
                   next: (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        var request = request
        let token = try await credential.token(insteadOf: nil)
        request.headerFields[.authorization] = "Bearer \(token)"
        let answer = try await next(request, body, baseURL)
        // (ended early, by this phone's clock or the hub's: once more with a new one)
        guard answer.0.status.code == 401, body.map({ $0.iterationBehavior == .multiple }) ?? true else { return answer }
        request.headerFields[.authorization] = "Bearer \(try await credential.token(insteadOf: token))"
        return try await next(request, body, baseURL)
    }
}
