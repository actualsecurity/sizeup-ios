import Foundation

/// What the hub says while the app listens: only that something changed. The app then reads it anew.
public enum News: Equatable, Sendable {
    /// Listening from now on. What changed before isn't told, so everything has to be read once.
    case listening
    case changed(kind: String, id: String)
    /// Who there is for the rigs that haven't left.
    case manning
    /// Who is in the area changed.
    case area
    /// Nothing new, but the line is good.
    case quiet
    /// The hub is about to hang up.
    case closing(reason: String)
}

/// Server-Sent Events, as far as the hub uses them: one line each for the event's name and its data.
struct NewsReader {
    private struct Change: Decodable { let kind: String, id: String }
    private struct Close: Decodable { let reason: String }
    private var event = ""

    mutating func take(_ line: some StringProtocol) -> News? {
        let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let value = parts[1].drop { $0 == " " }
        if parts[0] == "event" { event = String(value) }
        guard parts[0] == "data" else { return nil }
        defer { event = "" }
        let data = Data(value.utf8)
        return switch event {
        case "hello": .listening
        case "change": (try? JSONDecoder().decode(Change.self, from: data)).map { .changed(kind: $0.kind, id: $0.id) }
        case "manning": .manning
        case "area": .area
        case "heartbeat": .quiet
        case "close": .closing(reason: (try? JSONDecoder().decode(Close.self, from: data))?.reason ?? "")
        default: nil
        }
    }
}

extension HubClient {
    /// Listens until the hub hangs up, the line goes dead or the task is cancelled.
    ///
    /// It never asks for what it missed: each time it starts, the app reads everything once anyway.
    public func news() -> AsyncThrowingStream<News, any Error> {
        AsyncThrowingStream { listener in
            let task = Task {
                do throws(HubFailure) {
                    try await listen { listener.yield($0) }
                    listener.finish()
                } catch { listener.finish(throwing: error) }
            }
            listener.onTermination = { _ in task.cancel() }
        }
    }

    private func listen(_ tell: (News) -> Void) async throws(HubFailure) {
        let token = try await credential.token(insteadOf: nil)
        var request = URLRequest(url: hub.appending(path: "api/v1/stream"))
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 35                             // (it says something every 15 s)
        do {
            let (bytes, response) = try await session.bytes(for: request)
            switch (response as? HTTPURLResponse)?.statusCode {
            case 200: break
            case 404: throw HubFailure.notServed
            default: throw HubFailure.busy                       // (a 401 too: the reads renew the token, or find out why not)
            }
            var reader = NewsReader()
            for try await line in bytes.lines { if let news = reader.take(line) { tell(news) } }
        } catch let failure as HubFailure { throw failure } catch { throw .unreachable }
    }
}
