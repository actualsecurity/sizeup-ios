import CryptoKit
import Foundation
import HTTPTypes
import OpenAPIRuntime
import SizeUpAPI

/// Site information at the hub (sizeup's `/api/v1/site` and `/me/site-…`). Nothing but `/meta` is asked of a hub that
/// hasn't the feature on.
///
/// The two sends are made by hand: the generated client leaves out `site`, and a file needs its length said and a long
/// wait.
public actor HubSite: SiteHub {
    typealias Upload = @Sendable (URLRequest, Data) async throws -> (Data, URLResponse)

    /// How long an upload may stand still on a weak signal.
    static let uploadTimeout: TimeInterval = 120
    /// A change or removal has somebody waiting for it.
    static let changeTimeout: TimeInterval = 20
    static let flagFor = Duration.seconds(60)

    private let client: HubClient
    private let upload: Upload
    private var flag: (isOn: Bool, at: ContinuousClock.Instant)?

    public init(_ client: HubClient) {
        let session = client.session.patient(Self.uploadTimeout)
        self.init(client) { $1.isEmpty ? try await session.data(for: $0) : try await session.upload(for: $0, from: $1) }
    }

    init(_ client: HubClient, upload: @escaping Upload) { (self.client, self.upload) = (client, upload) }

    private func isOn() async throws(HubFailure) -> Bool {
        if let flag, .now - flag.at < Self.flagFor { return flag.isOn }
        let api = client.api
        switch try await client.reaching({ try await api.getMeta() }) {
        case .ok(let ok):
            let isOn = try client.reading { try ok.body.json }.features.additionalProperties["site_info"] == true
            flag = (isOn, .now)
            return isOn
        case .default(let status, _): throw HubFailure(status: status)
        }
    }

    public func me() async throws(HubFailure) -> SiteMe {
        guard try await isOn() else { throw .notServed }
        let api = client.api
        guard case .ok(let ok) = try await client.reaching({ try await api.getMe() }) else { throw .unexpected }
        let me = try client.reading { try ok.body.json }
        // (says nothing of this person either way: nothing of theirs may be taken for it)
        guard let site = me.siteInfo else { throw .notServed }
        guard !me.email.isEmpty else { throw .unexpected }
        // (who they are, without their address being written on the phone)
        let person = SHA256.hash(data: Data(me.email.lowercased().utf8)).map { String(format: "%02x", $0) }.joined()
        return SiteMe(person: person, offer: site.add ? SiteOffer(
            points: site.pointKinds.map { SitePointKind($0.kind, label: $0.label) },
            documents: site.documentKinds.map { SiteDocumentKind($0.kind, name: $0.label) },
            notes: site.noteKinds?.map { SiteNoteKind($0.kind, name: $0.label) }) : nil)
    }

    public func record(at place: SitePlace) async throws(HubFailure) -> SiteRecord {
        guard try await isOn() else { throw .notServed }
        let api = client.api
        let answer = try await client.reaching {
            try await api.getSite(query: .init(lat: place.latitude, lon: place.longitude))
        }
        switch answer {
        case .ok(let ok): return SiteRecord(try client.reading { try ok.body.json })
        case .unauthorized: throw .signInNeeded
        case .forbidden: throw .notAllowed
        case .notFound: throw .notServed
        case .tooManyRequests, .serviceUnavailable: throw .busy
        case .default(let status, _): throw HubFailure(status: status)
        default: throw .unexpected
        }
    }

    public func picture(_ photo: String) async throws(HubFailure) -> Data { try await file(photo) }

    public func document(_ plan: String) async throws(HubFailure) -> Data { try await file(plan) }

    private func file(_ id: String) async throws(HubFailure) -> Data {
        guard let sent = try await client.document("/api/v1/documents/\(DocumentStore.number(id))/file", from: 0, tag: nil) else { throw .notServed }
        do { return try await Data(collecting: sent.body, upTo: SiteLimit.bytes) } catch { throw .unreachable }
    }

    // MARK: sending

    public func send(_ item: SiteItem, file: Data?) async throws(HubFailure) -> SiteAnswer {
        var choice = item.choice
        if choice == nil {
            // (saved where the hub couldn't be asked: never left to it to pick a building in silence)
            let record = try await record(at: item.place)
            // (its outline couldn't be read just now: "no building" would file it by its spot for good)
            guard let building = record.building else { throw .busy }
            guard let obvious = building.obvious else { return .refused(.building) }
            choice = obvious
        }
        let site = SiteBody(lat: item.place.latitude, lon: item.place.longitude, choice: choice?.id)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        switch item.what {
        case .note(let kind, let priority):
            let body = NoteBody(category: kind.code, text: item.note, priority: priority.rawValue, site: site)
            guard let data = try? encoder.encode(body) else { return .refused(.other) }
            return try await put("/api/v1/me/site-notes/\(item.id)", data, type: "application/json")
        case .point(let kind):
            let point = item.spot ?? item.place.point
            let body = PointBody(kind: kind.code, lat: point.latitude, lon: point.longitude, site: site,
                                 label: item.buildingName.flatMap { $0.isEmpty ? nil : String($0.prefix(60)) },
                                 note: item.note.isEmpty ? nil : item.note, level: item.floor.isEmpty ? nil : item.floor)
            guard let data = try? encoder.encode(body) else { return .refused(.other) }
            return try await put("/api/v1/me/site-points/\(item.id)", data, type: "application/json")
        case .photo, .plan:
            guard let file else { return .refused(.badFile) }
            var code = SiteDocumentKind.photo.code, heading: Double?
            if case .photo(_, let faces) = item.what { heading = faces }
            if case .plan(let kind, _) = item.what { code = kind.code }
            let details = DocumentBody(kind: code, title: item.sentTitle, site: site, floor: item.floor.isEmpty ? nil : item.floor,
                                       note: item.note.isEmpty ? nil : item.note, lat: item.spot?.latitude, lon: item.spot?.longitude,
                                       heading: item.spot == nil ? nil : heading)
            guard let json = try? encoder.encode(details),
                  let header = String(decoding: json, as: UTF8.self).addingPercentEncoding(withAllowedCharacters: Self.uriSafe),
                  let name = HTTPField.Name("X-Sizeup-Doc") else { return .refused(.other) }
            let type = file.starts(with: Data("%PDF".utf8)) ? "application/pdf" : file.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? "image/png" : "image/jpeg"
            return try await put("/api/v1/me/site-documents/\(item.id)", file, type: type, header: (name, header))
        }
    }

    /// What a URI component may hold as it is.
    private static let uriSafe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")

    private struct Refused: Decodable {
        struct Error: Decodable {
            let code: String
            let message: String?
            let retry_after_s: Double?
        }
        let error: Error
    }

    private func put(_ path: String, _ data: Data, type: String, header: (HTTPField.Name, String)? = nil) async throws(HubFailure) -> SiteAnswer {
        var request = HTTPRequest(method: .put, scheme: nil, authority: nil, path: path)
        request.headerFields[.contentType] = type
        request.headerFields[.contentLength] = String(data.count)
        if let header { request.headerFields[header.0] = header.1 }
        let status: Int, reply: Data, retryAfter: Double?
        do { (status, reply, retryAfter) = try await ask(request, data) }
        catch {
            if error == .notAllowed { return .refused(.notAllowed) }
            throw error
        }
        let refusal = (try? JSONDecoder().decode(Refused.self, from: reply))?.error
        switch status {
        case 200: return .taken
        case 408: throw .busy
        case 409 where refusal?.code == "site_full": return .refused(.full)
        case 409 where refusal?.code == "building_changed": return .refused(.building)
        case 413, 422: return .refused(.badFile)
        // (it has no code of its own: sizeup's words for it end "of the building")
        case 400: return .refused(refusal?.message?.hasSuffix("of the building") == true ? .tooFar : .other)
        case 404: throw .notServed
        case 429: return .later(seconds: max(1, refusal?.retry_after_s ?? retryAfter ?? 30))
        default: throw HubFailure(status: status)
        }
    }

    // MARK: changing and removing

    public func change(_ target: SiteTarget, _ change: SiteChange) async throws(HubFailure) -> SiteChangeAnswer {
        // (by hand: a cleared floor or direction is said as null, which the generated client leaves out)
        var body: [String: Any] = ["version": change.version]
        if let kind = change.kind { body["kind"] = kind.code }
        if let title = change.title { body["title"] = title }
        if let floor = change.floor { body[target.sort == .point ? "level" : "floor"] = floor.isEmpty ? NSNull() : floor as Any }
        if let note = change.note { body[target.sort == .note ? "text" : "note"] = note }
        if let category = change.category { body["category"] = category.code }
        if let priority = change.priority { body["priority"] = priority.rawValue }
        if let point = change.point { (body["lat"], body["lon"]) = (point.latitude, point.longitude) }
        if let heading = change.heading { body["heading"] = heading.map { Heading.normal($0) as Any } ?? NSNull() }
        guard let data = try? JSONSerialization.data(withJSONObject: body, options: .sortedKeys) else { throw .unexpected }
        var request = HTTPRequest(method: .put, scheme: nil, authority: nil, path: try path(of: target))
        request.headerFields[.contentType] = "application/json"
        request.headerFields[.contentLength] = String(data.count)
        return try await settle(request, data)
    }

    public func remove(_ target: SiteTarget, version: Int) async throws(HubFailure) -> SiteChangeAnswer {
        try await settle(HTTPRequest(method: .delete, scheme: nil, authority: nil, path: "\(try path(of: target))?version=\(version)"), Data())
    }

    private func path(of target: SiteTarget) throws(HubFailure) -> String {
        // (the hub's ids are numbers: nothing else goes into a path)
        guard let number = Int(target.id), number >= 0 else { throw .unexpected }
        let kind = switch target.sort {
        case .point: "points"
        case .document: "documents"
        case .note: "notes"
        }
        return "/api/v1/me/site/\(kind)/\(number)"
    }

    private struct Changed: Decodable { let result: String }

    private func settle(_ request: HTTPRequest, _ data: Data) async throws(HubFailure) -> SiteChangeAnswer {
        let status: Int, reply: Data
        do { (status, reply, _) = try await ask(request, data, within: Self.changeTimeout) }
        catch {
            if error == .notAllowed { return .refused(.notAllowed) }
            throw error
        }
        let refusal = (try? JSONDecoder().decode(Refused.self, from: reply))?.error
        switch status {
        case 200:
            guard let result = (try? JSONDecoder().decode(Changed.self, from: reply))?.result else { throw .unexpected }
            return result == "removed" ? .removed : .saved
        case 409 where refusal?.code == "version_conflict": return .conflict
        case 409 where refusal?.code == "site_full": return .refused(.full)
        case 400: return .refused(refusal?.message?.hasSuffix("of the building") == true ? .tooFar : .other)
        case 404:
            // (no such item, or the whole feature switched off: asked anew which)
            flag = nil
            guard try await isOn() else { throw .notServed }
            return .removed
        case 408, 429: throw .busy
        default: throw HubFailure(status: status)
        }
    }

    /// Sent once with this sign-in: the status, what came back, and how long to wait where it says.
    private func ask(_ request: HTTPRequest, _ data: Data, within: TimeInterval? = nil) async throws(HubFailure) -> (Int, Data, Double?) {
        do {
            let upload = upload
            let (response, body) = try await BearerToken(credential: client.credential).intercept(
                request, body: HTTPBody(data), baseURL: client.hub, operationID: "site"
            ) { request, body, base in
                guard let url = URL(string: base.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + (request.path ?? "")),
                      let body else { throw HubFailure.unexpected }
                var out = URLRequest(url: url)
                if let within { out.timeoutInterval = within }
                out.httpMethod = request.method.rawValue
                for field in request.headerFields { out.setValue(field.value, forHTTPHeaderField: field.name.rawName) }
                let (reply, response) = try await upload(out, try await Data(collecting: body, upTo: SiteLimit.bytes))
                guard let response = response as? HTTPURLResponse else { throw HubFailure.unexpected }
                var head = HTTPResponse(status: .init(code: response.statusCode))
                head.headerFields[.retryAfter] = response.value(forHTTPHeaderField: "Retry-After")
                return (head, HTTPBody(reply))
            }
            var reply = Data()
            if let body { reply = try await Data(collecting: body, upTo: 1 << 20) }
            return (response.status.code, reply, response.headerFields[.retryAfter].flatMap(Double.init))
        } catch let failure as HubFailure {
            throw failure
        } catch let error as URLError {
            // (only no way there at all says so; anything cut off on its way counts as a try)
            throw [.notConnectedToInternet, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed].contains(error.code) ? .unreachable : .busy
        } catch { throw .unexpected }
    }
}

private struct SiteBody: Encodable {
    let lat, lon: Double
    let choice: String?
}

private struct PointBody: Encodable {
    let kind: String
    let lat, lon: Double
    let site: SiteBody
    let label, note, level: String?
}

private struct NoteBody: Encodable {
    let category, text: String
    let priority: Int
    let site: SiteBody
}

private struct DocumentBody: Encodable {
    let kind, title: String
    let site: SiteBody
    let floor, note: String?
    let lat, lon, heading: Double?
}

extension SiteRecord {
    init(_ site: Components.Schemas.Site) {
        let at = site.building
        // (with its outline unread, "none" means nothing: not offered as an answer)
        let building = site.failed.contains("building") ? nil : SiteBuilding(
            label: at.label, match: .init(rawValue: at.match.rawValue) ?? .nearest, outline: Self.rings(at.outline),
            choices: at.choices.map { SiteChoice(id: $0.id, label: $0.label, spot: $0.spot) })
        let points = (site.points ?? []).map { p in
            SitePoint(id: p.id, kind: SitePointKind(p.kind, label: site.kinds.points.first { $0.kind == p.kind }?.label), label: p.label,
                      floor: p.level ?? "", note: p.note, point: Point(latitude: p.lat, longitude: p.lon), isNearby: p.nearby, isReviewDue: p.reviewDue,
                      version: p.version, canChange: p.canChange, atAddress: p.atAddress)
        }
        var photos: [Photo] = [], plans: [Plan] = []
        for entry in site.documents ?? [] {
            let d = entry.value1, mine = entry.value2
            let point = d.lat.flatMap { lat in d.lon.map { Point(latitude: lat, longitude: $0) } }
            if d.kind == SiteDocumentKind.photo.code {
                photos.append(Photo(id: d.id, title: d.title, floor: d.floor ?? "", note: d.note ?? "", point: point, heading: d.heading, isNearby: d.nearby,
                                    version: mine.version, canChange: mine.canChange, atAddress: d.atAddress))
            } else {
                plans.append(Plan(id: d.id, title: d.title, floor: d.floor ?? "", isNearby: d.nearby, note: d.note ?? "",
                                  kindName: site.kinds.documents.first { $0.kind == d.kind }?.label ?? "Plan", point: point, heading: d.heading,
                                  version: mine.version, canChange: mine.canChange, atAddress: d.atAddress))
            }
        }
        let notes = (site.notes ?? []).map { n in
            Note(id: n.id, category: SiteNoteKind(n.category, name: n.categoryLabel), text: n.text, priority: SiteNotePriority(rawValue: n.priority) ?? .normal,
                 isReviewDue: n.reviewDue, expires: n.expiresAt.map { Date(timeIntervalSince1970: $0) }, isNearby: n.nearby, version: n.version, canChange: n.canChange,
                 atAddress: n.atAddress)
        }
        // (this address's own first; each keeps the hub's order. The notes are put so by the record itself.)
        func own<T>(_ all: [T], _ other: KeyPath<T, String?>) -> [T] { all.filter { $0[keyPath: other] == nil } + all.filter { $0[keyPath: other] != nil } }
        self.init(address: at.label, notes: notes, points: own(points, \.atAddress), photos: own(photos, \.atAddress), plans: own(plans, \.atAddress), isPartial: !site.failed.isEmpty, building: building)
    }

    /// The outer ring of each building, from GeoJSON's [lon, lat].
    private static func rings(_ outline: Components.Schemas.Site.BuildingPayload.OutlinePayload?) -> [[Point]] {
        guard let outline, let data = try? JSONEncoder().encode(outline.coordinates) else { return [] }
        func points(_ ring: [[Double]]) -> [Point] { ring.compactMap { $0.count >= 2 ? Point(latitude: $0[1], longitude: $0[0]) : nil } }
        if outline._type == .polygon {
            return (try? JSONDecoder().decode([[[Double]]].self, from: data))?.first.map { [points($0)] } ?? []
        }
        return (try? JSONDecoder().decode([[[[Double]]]].self, from: data))?.compactMap { $0.first.map(points) } ?? []
    }
}
