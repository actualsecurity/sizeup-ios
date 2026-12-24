import Foundation
import Network

/// A hub on this Mac's loopback for one test: it answers the app with the spec's own example answers, changed as the test
/// likes. No sizeup checkout, no network, nothing real.
final class StubHub: @unchecked Sendable {
    typealias JSON = [String: Any]

    private let queue = DispatchQueue(label: "stub hub")
    private let listener: NWListener
    private var answers: [String: JSON] = [:]
    private var isDown = false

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

    /// From now on every request is cut off, as when the phone loses the hub.
    func goDown() { queue.sync { isDown = true } }

    /// One of the spec's examples, as vendored for SizeUpKit's tests.
    static func example(_ name: String) throws -> JSON {
        let file = URL(filePath: #filePath).appending(path: "../../SizeUpKit/Tests/SizeUpKitTests/Fixtures/\(name).json").standardized
        guard let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? JSON else { throw CocoaError(.fileReadCorruptFile) }
        return json
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
            guard let self, !isDown, let data, let line = String(data: data, encoding: .utf8)?.split(separator: "\r\n").first else { return connection.cancel() }
            let path = line.split(separator: " ").dropFirst().first.map(String.init) ?? ""
            let json = answers[path]
            let error: JSON = ["error": ["code": "not_found", "message": "No such thing"]]
            let body = (try? JSONSerialization.data(withJSONObject: json ?? error)) ?? Data()
            let head = "HTTP/1.1 \(json == nil ? "404 Not Found" : "200 OK")\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}
