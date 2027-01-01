import Foundation
import HTTPTypes
import OpenAPIRuntime

/// The map's reads (`/api/v1/map/...`). Asked past the generated client: the readers want the bytes as they came, with
/// the marks and the ranges the client doesn't give. All of it at low priority, so that a call's own requests go first.
public struct HubMapSource: MapSource, MapFileSource {
    typealias Send = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    let hub: URL, credential: any Credential
    let send: Send

    private struct Answer {
        let status: Int
        let headers: HTTPFields
        let data: Data
        var retryAfter: TimeInterval? { headers[.retryAfter].flatMap(TimeInterval.init) }
        var isLater: Bool { status == 429 || status == 503 }
    }

    public func read(_ what: MapRead, etag: String?) async throws(HubFailure) -> MapReply {
        let answer = try await get("/api/v1/map/\(what.rawValue)", etag: etag)
        switch answer.status {
        case 200: return .new(answer.data, etag: answer.headers[.eTag])
        case 304: return .unchanged
        case _ where answer.isLater: return .later(after: answer.retryAfter)
        case 404: throw .notServed
        case let status: throw HubFailure(status: status)
        }
    }

    // (a 404: the hub has none, or it is switched off; what is on the phone stays)
    public func baseMapInfo() async throws(HubFailure) -> MapAnswer {
        try Self.file(try await get("/api/v1/map/base", etag: nil))
    }

    public func outlineIndex(etag: String?) async throws(HubFailure) -> MapAnswer {
        try Self.file(try await get("/api/v1/map/outlines", etag: etag))
    }

    public func outlineTile(x: Int, y: Int) async throws(HubFailure) -> MapAnswer {
        try Self.file(try await get("/api/v1/map/outlines/15/\(x)/\(y)", etag: nil))
    }

    public func part(of what: MapDownload, from start: Int, count: Int, ifRange: String?) async throws(HubFailure) -> MapPartAnswer {
        let path = switch what {
        case .base(let version): "/api/v1/map/base/\(version)"
        case .allOutlines: "/api/v1/map/outlines/all"
        }
        var fields = HTTPFields()
        fields[.range] = "bytes=\(start)-\(start + count - 1)"
        if let ifRange { fields[.ifRange] = ifRange }
        // (the file's own bytes: a range of a squeezed answer would be of another file)
        fields[.acceptEncoding] = "identity"
        let answer = try await get(path, etag: nil, with: fields)
        let tag = answer.headers[.eTag]
        switch answer.status {
        case 200: return .part(MapPart(data: answer.data, start: 0, total: answer.data.count, etag: tag))
        case 206:
            // ("bytes 100-999/1000")
            guard let range = answer.headers[.contentRange]?.wholeMatch(of: /bytes (\d+)-\d+\/(\d+)/),
                  let from = Int(range.1), let total = Int(range.2) else { throw .unexpected }
            return .part(MapPart(data: answer.data, start: from, total: total, etag: tag))
        case _ where answer.isLater: return .later(after: answer.retryAfter)
        case 404: throw .notServed
        case 416: throw .unexpected
        case let status: throw HubFailure(status: status)
        }
    }

    private static func file(_ answer: Answer) throws(HubFailure) -> MapAnswer {
        switch answer.status {
        case 200: return .new(answer.data, etag: answer.headers[.eTag])
        case 304: return .unchanged
        case _ where answer.isLater: return .later(after: answer.retryAfter)
        case 404: throw .notServed
        case let status: throw HubFailure(status: status)
        }
    }

    private func get(_ path: String, etag: String?, with fields: HTTPFields = [:]) async throws(HubFailure) -> Answer {
        var request = HTTPRequest(method: .get, scheme: nil, authority: nil, path: path, headerFields: fields)
        if let etag { request.headerFields[.ifNoneMatch] = etag }
        let send = send
        do {
            let (response, body) = try await BearerToken(credential: credential).intercept(
                request, body: nil, baseURL: hub, operationID: "map"
            ) { request, _, base in
                guard let url = URL(string: base.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + (request.path ?? ""))
                else { throw HubFailure.unexpected }
                var out = URLRequest(url: url)
                // (the map's files, not its reads: never in Low Data Mode, whatever the phone said a moment ago)
                out.allowsConstrainedNetworkAccess = !(path.hasPrefix("/api/v1/map/base") || path.hasPrefix("/api/v1/map/outlines"))
                for field in request.headerFields { out.setValue(field.value, forHTTPHeaderField: field.name.rawName) }
                let (data, response) = try await send(out)
                guard let response = response as? HTTPURLResponse else { throw HubFailure.unexpected }
                var head = HTTPResponse(status: .init(code: response.statusCode))
                for name in [HTTPField.Name.eTag, .retryAfter, .contentRange] {
                    head.headerFields[name] = response.value(forHTTPHeaderField: name.rawName)
                }
                return (head, HTTPBody(data))
            }
            var data = Data()
            if let body { data = try await Data(collecting: body, upTo: 64_000_000) }
            return Answer(status: response.status.code, headers: response.headerFields, data: data)
        } catch let failure as HubFailure {
            throw failure
        } catch is URLError {
            throw .unreachable
        } catch { throw .unexpected }
    }
}

private final class LowPriority: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_: URLSession, didCreateTask task: URLSessionTask) { task.priority = URLSessionTask.lowPriority }
}

extension HubClient {
    public var map: HubMapSource {
        let session = session
        return HubMapSource(hub: hub, credential: credential) { try await session.data(for: $0, delegate: LowPriority()) }
    }

    /// What the hub has switched on.
    public func features() async throws(HubFailure) -> [String: Bool] {
        switch try await reaching({ try await api.getMeta() }) {
        case .ok(let ok): return try reading { try ok.body.json }.features.additionalProperties
        case .default(let status, _): throw HubFailure(status: status)
        }
    }
}
