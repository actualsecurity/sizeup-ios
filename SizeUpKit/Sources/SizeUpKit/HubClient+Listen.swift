import Foundation

extension HubClient: LiveRadio {
    public func listeningServed() async throws(HubFailure) -> Bool {
        switch try await reaching({ try await api.getMeta() }) {
        case .ok(let ok): return try reading { try ok.body.json }.features.additionalProperties["listen"] == true
        case .default(let status, _): throw HubFailure(status: status)
        }
    }

    private static func hear(_ hear: String?, _ why: String?) -> LiveChannel.Hear? {
        switch (hear, why) {
        case ("live", _): .live
        case ("after", _): .after
        case ("none", "no_receiver"): .noReceiver
        case ("none", "station_away"): .stationAway
        case ("none", _): .cannot
        default: nil
        }
    }

    public func liveChannels() async throws(HubFailure) -> [LiveChannel] {
        switch try await reaching({ try await api.listChannels() }) {
        case .ok(let ok):
            return try reading { try ok.body.json }.items.map {
                LiveChannel(id: $0.key, name: $0.name, group: $0.group, isOurs: $0.ours,
                            isFirst: $0.ours && ["fire", "ems"].contains($0.service),
                            hear: Self.hear($0.hear, $0.hearWhy))
            }
        case .unauthorized: throw .signInNeeded
        case .forbidden: throw .notAllowed
        case .tooManyRequests, .serviceUnavailable: throw .busy
        case .notModified: throw .unexpected
        case .default(let status, _): throw HubFailure(status: status)
        }
    }

    /// The stream of lines is read by hand: it lasts as long as the listen. `busy`: too many are listening.
    public func listen(to channels: [String], first: [String], have: [String],
                       since: Date?) -> AsyncThrowingStream<ListenLine, any Error> {
        AsyncThrowingStream { lines in
            let task = Task {
                do throws(HubFailure) {
                    try await read(listenRequest(to: channels, first: first, have: have, since: since)) { lines.yield($0) }
                    lines.finish()
                } catch { lines.finish(throwing: error) }
            }
            lines.onTermination = { _ in task.cancel() }
        }
    }

    func listenRequest(to channels: [String], first: [String], have: [String], since: Date?) async throws(HubFailure) -> URLRequest {
        let token = try await credential.token(insteadOf: nil)
        var address = URLComponents(url: hub.appending(path: "api/v1/listen"), resolvingAgainstBaseURL: false)!
        address.queryItems = channels.map { URLQueryItem(name: "channel", value: $0) }
            + first.map { URLQueryItem(name: "priority", value: $0) } + have.map { URLQueryItem(name: "have", value: $0) }
            // (a hub that doesn't send them ignores both)
            + [URLQueryItem(name: "recordings", value: "true")]
            + (since.map { [URLQueryItem(name: "since", value: String(format: "%.1f", $0.timeIntervalSince1970))] } ?? [])
        // (a plus is left as it is, and the hub would read a space)
        address.percentEncodedQuery = address.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        var request = URLRequest(url: address.url!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 12                             // (nothing for this long: the line is dead)
        return request
    }

    private func read(_ request: URLRequest, _ tell: (ListenLine) -> Void) async throws(HubFailure) {
        do {
            let (bytes, response) = try await session.bytes(for: request)
            switch (response as? HTTPURLResponse)?.statusCode {
            case 200: break
            case 401, 403:
                // (an ordinary read renews the token, or says why it can't)
                do { _ = try await liveChannels() } catch HubFailure.busy {
                    // (an update under way: not the same as too many listening)
                    throw HubFailure.unreachable
                }
                throw HubFailure.unreachable
            case 404: throw HubFailure.notServed
            case 429: throw HubFailure.busy
            default: throw HubFailure.unreachable                // (a deploy: it is tried again)
            }
            for try await line in bytes.lines { if let line = ListenLine(line) { tell(line) } }
        } catch let failure as HubFailure { throw failure } catch { throw .unreachable }
    }

    public func keep(_ listen: String) async throws(HubFailure) -> [String]? {
        switch try await reaching({ try await api.keepListen(path: .init(listenId: listen)) }) {
        case .ok(let ok): return try reading { try ok.body.json }.channels
        case .notFound: return nil
        case .unauthorized: throw .signInNeeded
        case .forbidden: throw .notAllowed
        case .tooManyRequests, .serviceUnavailable: throw .busy
        case .default(let status, _): throw HubFailure(status: status)
        }
    }

    public func end(_ listen: String) async {
        // (if it gets lost, the lease lapses by itself)
        _ = try? await api.endListen(path: .init(listenId: listen))
    }
}
