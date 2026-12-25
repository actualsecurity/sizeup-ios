import Foundation
import Network
import Synchronization
import Testing
@testable import SizeUpKit

/// Answers everything with one answer, and keeps what was asked.
private final class Door: Sendable {
    final class Asked: Sendable {
        private let all = Mutex<[String]>([])
        var texts: [String] { all.withLock { $0 } }
        func add(_ text: String) { all.withLock { $0.append(text) } }
    }

    private let listener: NWListener
    let asked = Asked()

    init(answering answer: String) throws {
        listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { [asked] connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                asked.add(String(decoding: data ?? Data(), as: UTF8.self))
                connection.send(content: Data(answer.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
    }

    func open() async -> URL {
        await withCheckedContinuation { ready in
            listener.stateUpdateHandler = { if case .ready = $0 { ready.resume() } }
            listener.start(queue: .global())
        }
        return URL(string: "http://127.0.0.1:\(listener.port!.rawValue)")!
    }
}

@Test func everyRequestCarriesThePassAndNoneIsLedAway() async throws {
    let elsewhere = try Door(answering: "HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n"), away = await elsewhere.open()
    let door = try Door(answering: "HTTP/1.1 302 Found\r\nLocation: \(away)/login\r\nContent-Length: 0\r\n\r\n"), hub = await door.open()
    let session = URLSession.hub(pass: DoorPass(id: "made-up.access", secret: "made up"))
    let (_, answer) = try await session.data(for: URLRequest(url: hub.appending(path: "api/v1/me")))
    #expect((answer as? HTTPURLResponse)?.statusCode == 302)
    let (_, streamed) = try await session.bytes(for: URLRequest(url: hub.appending(path: "api/v1/stream")))
    #expect((streamed as? HTTPURLResponse)?.statusCode == 302)
    let asked = door.asked.texts.map { $0.lowercased() }
    #expect(asked.count == 2 && asked.allSatisfy { $0.contains("cf-access-client-id: made-up.access") && $0.contains("cf-access-client-secret: made up") })
    #expect(elsewhere.asked.texts.isEmpty)
}

@Test func aLocalHubHasNoDoor() {
    #expect(DoorPass(id: "", secret: "") == nil && DoorPass(id: "made-up.access", secret: "") == nil)
}
