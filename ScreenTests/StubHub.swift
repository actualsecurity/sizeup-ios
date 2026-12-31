import Foundation
import Network

/// A hub on this Mac's loopback for one test: it answers the app with the spec's own example answers, changed as the test
/// likes. No sizeup checkout, no network, nothing real.
final class StubHub: @unchecked Sendable {
    typealias JSON = [String: Any]

    private let queue = DispatchQueue(label: "stub hub")
    private let listener: NWListener
    private var answers: [String: JSON] = [:]
    private var delays: [String: Double] = [:]
    private var timed: Set<String> = []
    private var recordings: [String: Data] = [:]
    private var pictures: [String: Data] = [:]
    private var isDown = false
    private var heads: [String] = []
    private var tells = false
    private var listeners: [NWConnection] = []
    private var bodies: [String: [JSON]] = [:]
    private var refusals: Set<String> = []
    private var limits: [String: Int] = [:]
    private var changes: [String: (path: String, json: JSON)] = [:]
    private var hasDesk = false, isRevoked = false
    private var ends: Date?, person = "d"
    private var radioLines: [String] = [], opened = 0

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { [weak self] in self?.serve($0) }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success else { throw CocoaError(.featureUnsupported) }
    }

    deinit { listener.cancel() }

    var address: String { "http://127.0.0.1:\(listener.port!.rawValue)" }

    func answer(_ path: String, _ json: JSON) { queue.sync { answers["/api/v1" + path] = json } }

    /// From now on `path` is answered that much later.
    func delay(_ path: String, seconds: Double) { queue.sync { delays["/api/v1" + path] = seconds } }

    /// From now on `path` says the time it answers, as the hub does.
    func tellTime(_ path: String) { queue.sync { _ = timed.insert("/api/v1" + path) } }

    /// A recording of nothing but silence: the Simulator plays through this Mac.
    func recording(_ id: String, seconds: Int) {
        func bytes<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        let samples = Data(repeating: 0xFF, count: 8000 * seconds)                     // (G.711 mu-law's zero)
        var wav = Data("RIFF".utf8) + bytes(UInt32(36 + samples.count)) + Data("WAVEfmt ".utf8) + bytes(UInt32(16))
        wav += bytes(UInt16(7)) + bytes(UInt16(1)) + bytes(UInt32(8000)) + bytes(UInt32(8000)) + bytes(UInt16(1)) + bytes(UInt16(8))
        wav += Data("data".utf8) + bytes(UInt32(samples.count)) + samples
        queue.sync { recordings["/api/v1/clips/\(id)/audio?format=mulaw"] = wav }
    }

    /// The empty lines that keep a listen's line alive, as the hub's do: without them the app takes it for dead.
    private func beat(_ connection: NWConnection) {
        queue.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, listeners.contains(where: { $0 === connection }) else { return }
            connection.send(content: Data("\n".utf8), completion: .idempotent)
            beat(connection)
        }
    }

    /// What a listen is sent. The line stays open, as the hub's does.
    func onAir(_ lines: [String]) { queue.sync { radioLines = lines } }
    /// One more line on the listens that are open.
    func alsoOnAir(_ line: String) {
        queue.sync { for one in listeners { one.send(content: Data((line + "\n").utf8), completion: .idempotent) } }
    }
    /// How many listens the app has opened.
    var listens: Int { queue.sync { opened } }

    /// From now on it wants a sign-in. Its page sends the app straight back.
    /// From now on this path has nothing: a 404.
    func forget(_ path: String) { queue.sync { answers["/api/v1" + path] = nil } }

    /// A picture at this path, as a document's page comes.
    func picture(_ path: String, _ jpeg: Data) { queue.sync { pictures["/api/v1" + path] = jpeg } }

    func askForSignIn() { queue.sync { hasDesk = true } }

    /// From now on it tells phones at once when something changes.
    func startTelling() { queue.sync { tells = true } }

    /// Who signs in from now on, as the hub names their phone.
    func nextPerson(_ device: String) { queue.sync { person = device } }
    /// When the sign-ins made from now on run out.
    var sessionEnds: Date? { get { queue.sync { ends } } set { queue.sync { ends = newValue } } }
    var listenerCount: Int { queue.sync { listeners.count } }

    func tell(_ kind: String) {
        queue.sync { for one in listeners { one.send(content: Data("event: change\ndata: {\"kind\":\"\(kind)\",\"id\":\"1\"}\n\n".utf8), completion: .idempotent) } }
    }

    /// Who there is for the rigs changed: no kind, no id.
    func tellManning() {
        queue.sync { for one in listeners { one.send(content: Data("event: manning\ndata: {}\n\n".utf8), completion: .idempotent) } }
    }

    /// Hangs up on everyone listening, and doesn't take them back.
    func stopTelling() {
        queue.sync {
            tells = false
            listeners.forEach { $0.cancel() }
            listeners = []
        }
    }

    /// The bodies of what the app has sent to be changed.
    func sent(_ path: String) -> [JSON] { queue.sync { bodies["/api/v1" + path] ?? [] } }

    /// Once the app has sent something to `sent`, `path` answers this.
    func answer(_ path: String, _ json: JSON, after sent: String) { queue.sync { changes["/api/v1" + sent] = ("/api/v1" + path, json) } }

    /// Refuses whatever is sent to `path`: the call was closed.
    func refuse(_ path: String) { queue.sync { _ = refusals.insert("/api/v1" + path) } }

    /// From now on `path` is over its limit, for `seconds`.
    func limit(_ path: String, seconds: Int) { queue.sync { limits["/api/v1" + path] = seconds } }
    /// The head of every request for `path`, also of those cut off.
    func asked(_ path: String) -> [String] { queue.sync { heads.filter { $0.hasPrefix("GET /api/v1\(path) ") } } }

    func comeBack() { queue.sync { isDown = false } }

    func forgetAnswers() { queue.sync { answers = [:] } }

    /// An admin takes this phone off the list.
    func revoke() { queue.sync { isRevoked = true } }

    /// From now on every request is cut off, as when the phone loses the hub.
    func goDown() { queue.sync { isDown = true } }

    /// The spec's answers to a call as a hub from before driver lists sends them: every rig in one group, nobody said to
    /// be crew, and the two people the screens here are written around.
    static func responses() throws -> JSON {
        var list = try example("ResponseList")
        guard var choice = list["rig_choice"] as? JSON, let items = list["items"] as? [JSON] else { throw CocoaError(.fileReadCorruptFile) }
        choice["rigs"] = (choice["rigs"] as? [JSON] ?? []) + (choice["others"] as? [JSON] ?? [])
        (choice["drives"], choice["from_list"], choice["others"]) = (nil, nil, nil)
        (list["rig_choice"], list["items"]) = (choice, items.filter { $0["crew"] == nil })
        return list
    }

    /// One of the spec's examples, as vendored for SizeUpKit's tests.
    static func example(_ name: String) throws -> JSON {
        let file = URL(filePath: #filePath).appending(path: "../../SizeUpKit/Tests/SizeUpKitTests/Fixtures/\(name).json").standardized
        guard let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? JSON else { throw CocoaError(.fileReadCorruptFile) }
        return json
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(Data(), on: connection)
    }

    /// (a body can come after its head)
    private func receive(_ soFar: Data, on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] more, _, _, _ in
            if let self, let more { let head = String(decoding: soFar + more, as: UTF8.self); if head.contains("\r\n\r\n") { heads.append(head) } }
            guard let self, !isDown, let more else { return connection.cancel() }
            let data = soFar + more, parts = String(decoding: data, as: UTF8.self).split(separator: "\r\n\r\n", maxSplits: 1, omittingEmptySubsequences: false)
            let length = parts[0].firstMatch(of: /(?i)content-length: (\d+)/).flatMap { Int($0.1) } ?? 0
            guard parts.count == 2, parts[1].utf8.count >= length else { return receive(data, on: connection) }
            guard let line = parts[0].split(separator: "\r\n").first else { return connection.cancel() }
            let isPut = line.hasPrefix("PUT ") || line.hasPrefix("DELETE ")
            let path = line.split(separator: " ").dropFirst().first.map(String.init) ?? ""
            if path.hasPrefix("/auth/v1/") { return send(sign(path), on: connection) }
            // (once there is a desk, only its token opens anything)
            let isRefused = hasDesk && !String(decoding: data, as: UTF8.self).contains("Bearer good")
            if isRefused || isRevoked { return send(("401 Unauthorized", ["error": ["code": "device_revoked", "message": "x"]], nil), on: connection) }
            if tells, path == "/api/v1/stream" {
                listeners.append(connection)
                let start = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-store\r\n\r\nretry: 3000\n\nevent: hello\ndata: {}\n\n"
                return connection.send(content: Data(start.utf8), completion: .idempotent)
            }
            if path.hasPrefix("/api/v1/listen?"), !radioLines.isEmpty {
                opened += 1
                listeners.append(connection)
                let start = "HTTP/1.1 200 OK\r\nContent-Type: application/x-ndjson\r\nCache-Control: no-store\r\n\r\n"
                beat(connection)
                return connection.send(content: Data((start + radioLines.map { $0 + "\n" }.joined()).utf8), completion: .idempotent)
            }
            // (some paths have a key the app made up in them)
            let shape = path.replacing(/[0-9a-f]{8}-[0-9a-f-]{27}/, with: "*")
            if isPut {
                let body = (try? JSONSerialization.jsonObject(with: Data(parts[1].utf8)) as? JSON) ?? [:]
                bodies[path, default: []].append(body)
                if shape != path { bodies[shape, default: []].append(body) }
                if let change = changes[path] ?? changes[shape] { answers[change.path] = change.json }
            }
            if isPut, refusals.contains(path) { return send(("409 Conflict", ["error": ["code": "call_closed", "message": "x"]], nil), on: connection) }
            if let jpeg = pictures[path] {
                let head = "HTTP/1.1 200 OK\r\nContent-Type: image/jpeg\r\nContent-Length: \(jpeg.count)\r\nConnection: close\r\n\r\n"
                return connection.send(content: Data(head.utf8) + jpeg, completion: .contentProcessed { _ in connection.cancel() })
            }
            if let sound = recordings[path] {
                let head = "HTTP/1.1 200 OK\r\nContent-Type: audio/wav\r\nContent-Length: \(sound.count)\r\nConnection: close\r\n\r\n"
                return connection.send(content: Data(head.utf8) + sound, completion: .contentProcessed { _ in connection.cancel() })
            }
            let bare = String(path.prefix { $0 != "?" })
            if let seconds = limits[bare] {
                let body = Data(#"{"error": {"code": "rate_limited", "message": "x"}}"#.utf8)
                let head = "HTTP/1.1 429 Too Many Requests\r\nRetry-After: \(seconds)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                return connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
            }
            let json = answers[path] ?? answers[bare] ?? answers[shape] ?? answers[path.split(separator: "/").dropLast().map { "/" + $0 }.joined() + "/*"]
            let error: JSON = ["error": ["code": "not_found", "message": "No such thing"]]
            // (Xcode 26.6 does not see that only this queue ever has it)
            nonisolated(unsafe) let answer: Answer = (json == nil ? "404 Not Found" : "200 OK", json ?? error, nil)
            let isTimed = timed.contains(path) && json != nil
            let go: @Sendable () -> Void = { [self] in send(isTimed ? (answer.status, answer.json.merging(["server_time": Date.now.timeIntervalSince1970]) { $1 }, nil) : answer, on: connection) }
            guard let delay = delays[path] else { return go() }
            queue.asyncAfter(deadline: .now() + delay, execute: go)
        }
    }

    private typealias Answer = (status: String, json: JSON, location: String?)

    private func sign(_ path: String) -> Answer {
        if path.hasPrefix("/auth/v1/authorize"), let asked = URLComponents(string: path)?.queryItems {
            let facts = Dictionary(asked.map { ($0.name, $0.value ?? "") }) { $1 }
            return ("302 Found", [:], "\(facts["redirect_uri"] ?? "")?code=c&state=\(facts["state"] ?? "")")
        }
        if isRevoked { return ("401 Unauthorized", ["error": "device_revoked"], nil) }
        let ends = ends.map { ["session_expires_at": $0.timeIntervalSince1970] as JSON } ?? [:]
        return ("200 OK", ["access_token": "good", "refresh_token": "r", "device_id": person, "token_type": "Bearer", "expires_in": 900].merging(ends) { $1 }, nil)
    }

    private func send(_ answer: Answer, on connection: NWConnection) {
        let body = (try? JSONSerialization.data(withJSONObject: answer.json)) ?? Data()
        let location = answer.location.map { "Location: \($0)\r\n" } ?? ""
        let head = "HTTP/1.1 \(answer.status)\r\n\(location)Content-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
    }
}
