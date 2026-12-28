import Foundation
import HTTPTypes
import OpenAPIRuntime
import Testing
@testable import SizeUpKit

/// Answers each path with what it was told to, and keeps what was asked.
private actor SiteLine: ClientTransport {
    private var answers: [String: (Int, Data)] = [:]
    private(set) var asked: [String] = []

    func say(_ path: String, _ status: Int = 200, _ body: Data) { answers[path] = (status, body) }

    func send(_ request: HTTPRequest, body _: HTTPBody?, baseURL _: URL, operationID _: String) async throws -> (HTTPResponse, HTTPBody?) {
        let path = String((request.path ?? "").prefix { $0 != "?" })
        asked.append(path)
        guard let answer = answers[path] else { return (HTTPResponse(status: .notFound), nil) }
        return (HTTPResponse(status: .init(code: answer.0), headerFields: [.contentType: "application/json"]), HTTPBody(answer.1))
    }

    nonisolated func client() -> HubClient { HubClient(hub: hub, credential: FixedToken("a-token"), transport: self) }
}

private final class Uploads: @unchecked Sendable {
    private let lock = NSLock()
    private var _sent: [(request: URLRequest, body: Data)] = []
    private var _status = 200
    private var _answer = Data()
    var sent: [(request: URLRequest, body: Data)] { lock.withLock { _sent } }

    func say(_ status: Int, _ body: String = "{}") { lock.withLock { (_status, _answer) = (status, Data(body.utf8)) } }

    func take(_ request: URLRequest, _ body: Data) -> (Data, URLResponse) {
        lock.withLock {
            _sent.append((request, body))
            return (_answer, HTTPURLResponse(url: request.url!, statusCode: _status, httpVersion: nil, headerFields: nil)!)
        }
    }
}

private func data(_ json: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: json) }

private func meta(_ isOn: Bool) -> [String: Any] {
    ["api": "v1", "min_app": ["ios": "1.0", "android": "1.0"], "features": ["site_info": isOn], "server_time": 1767225600.0]
}

private func made(_ isOn: Bool = true) async throws -> (HubSite, SiteLine, Uploads) {
    let line = SiteLine(), uploads = Uploads()
    await line.say("/api/v1/meta", 200, try data(meta(isOn)))
    return (HubSite(line.client()) { uploads.take($0, $1) }, line, uploads)
}

private let spot = SitePlace(Point(latitude: 41.5, longitude: -73.5))

private func body(_ data: Data) throws -> [String: Any] { try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any]) }

struct HubSiteTests {
    @Test func switchedOffNothingButTheFlagIsAsked() async throws {
        let (site, line, _) = try await made(false)
        await #expect(throws: HubFailure.notServed) { try await site.me() }
        await #expect(throws: HubFailure.notServed) { try await site.record(at: spot) }
        #expect(await line.asked == ["/api/v1/meta"])
    }

    @Test func whatIsRecordedComesWithItsBuilding() async throws {
        let (site, line, _) = try await made()
        await line.say("/api/v1/site", 200, try data(fixture("Site")))
        let record = try await site.record(at: spot)
        #expect(record.notes.map(\.category) == [SiteNoteKind("hazard", name: "Hazard")] && record.notes.map(\.priority) == [.high])
        #expect(record.notes.map(\.canChange) == [true] && record.notes.first?.text == "Propane cylinders in the rear shed.")
        #expect(record.points.map(\.kind.name) == ["Knox box"])
        #expect(record.photos.map(\.heading) == [270] && record.plans.isEmpty)
        #expect(record.building?.match == .inside && record.building?.outline.first?.count == 4)
        #expect(record.building?.outline.first?.first == Point(latitude: 41.4999, longitude: -73.5001))
        #expect(record.building?.obvious?.spot == false)
        #expect(record.points.map(\.canChange) == [true] && record.photos.map(\.version) == [1])
    }

    @Test func whatIsFiledUnderAnotherAddressSaysSoAndComesAfter() async throws {
        let (site, line, _) = try await made()
        var answer = try fixture("Site")
        var points = try #require(answer["points"] as? [[String: Any]])
        var other = points[0]
        (other["id"], other["at_address"], other["nearby"]) = ("4", "109 Example St", true)
        points.insert(other, at: 0)
        answer["points"] = points
        var notes = try #require(answer["notes"] as? [[String: Any]])
        var theirs = notes[0]
        // (a hazard of high priority, which would sort first were it this address's)
        (theirs["id"], theirs["at_address"], theirs["category"], theirs["priority"]) = ("900", "109 Example St", "hazard", 1)
        notes.insert(theirs, at: 0)
        answer["notes"] = notes
        await line.say("/api/v1/site", 200, try data(answer))
        let record = try await site.record(at: spot)
        #expect(record.points.map(\.id) == ["3", "4"] && record.points.map(\.atAddress) == [nil, "109 Example St"])
        // (the hub's word on who may change it stands; the address is said instead of "may be next door")
        #expect(record.points.map(\.canChange) == [true, true])
        #expect(record.points.last?.recorded.fullName == "Knox box, at 109 Example St")
        #expect(record.notes.last?.id == "900" && record.notes.last?.atAddress == "109 Example St" && record.notes.first?.atAddress == nil)
        #expect(record.notes.last?.recorded.atAddress == "109 Example St" && record.notes.last?.priority == .high)
    }

    @Test func aPointSaysWhichBuildingItIsFor() async throws {
        let (site, _, uploads) = try await made()
        let item = SiteItem(.point(SitePointKind("fdc")), at: spot, floor: "1", choice: SiteChoice(id: "abc", label: "100 Example Ave"))
        guard case .taken = try await site.send(item, file: nil) else { return #expect(Bool(false)) }
        let sent = try #require(uploads.sent.first)
        #expect(sent.request.url?.path == "/api/v1/me/site-points/\(item.id)" && sent.request.httpMethod == "PUT")
        #expect(sent.request.value(forHTTPHeaderField: "Authorization") == "Bearer a-token")
        let json = try body(sent.body)
        #expect(json["kind"] as? String == "fdc" && json["level"] as? String == "1")
        #expect((json["site"] as? [String: Any])?["choice"] as? String == "abc")
    }

    @Test func anAddressNoteIsSentWithNoPlaceOnTheMap() async throws {
        let (site, _, uploads) = try await made()
        let item = SiteItem(.note(SiteNoteKind("hazard", name: "Hazard"), .high), at: spot, note: String(repeating: "a", count: 600),
                            choice: SiteChoice(id: "abc", label: "100 Example Ave"))
        #expect(item.note.count == 500 && item.spot == nil && item.name == "Hazard note")
        guard case .taken = try await site.send(item, file: nil) else { return #expect(Bool(false)) }
        let sent = try #require(uploads.sent.first)
        #expect(sent.request.url?.path == "/api/v1/me/site-notes/\(item.id)" && sent.request.httpMethod == "PUT")
        let json = try body(sent.body)
        #expect(Set(json.keys) == ["category", "text", "priority", "site"] && json["category"] as? String == "hazard" && json["priority"] as? Int == 1)
        #expect((json["site"] as? [String: Any])?["choice"] as? String == "abc")
    }

    @Test func aNoteIsChangedAndRemovedOnItsOwnAddress() async throws {
        let (site, _, uploads) = try await made()
        uploads.say(200, #"{"result":"saved"}"#)
        let target = SiteTarget(.note, "5")
        let change = SiteChange(version: 2, note: "Invented words.", category: SiteNoteKind("access", name: "Access"), priority: .low)
        #expect(try await site.change(target, change) == .saved)
        #expect(try await site.remove(target, version: 3) == .saved)
        #expect(uploads.sent.map { "\($0.request.httpMethod!) \($0.request.url!.path)" } == ["PUT /api/v1/me/site/notes/5", "DELETE /api/v1/me/site/notes/5"])
        let json = try body(uploads.sent[0].body)
        #expect(Set(json.keys) == ["version", "text", "category", "priority"] && json["text"] as? String == "Invented words." && json["priority"] as? Int == 3)
        #expect(uploads.sent[1].request.url?.query == "version=3")
    }

    @Test(arguments: [true, false]) func noteKindsComeOnlyWhereTheHubSendsThem(sent: Bool) async throws {
        let (site, line, _) = try await made()
        var info: [String: Any] = ["add": true, "point_kinds": [], "document_kinds": []]
        if sent { info["note_kinds"] = [["kind": "access", "label": "Access/Knox"], ["kind": "hazard", "label": "Hazard"]] }
        await line.say("/api/v1/me", 200, try data(["email": "person@example.org", "name": "A Person", "role": "member", "tier": "member",
                                                    "device_id": "d", "site_info": info]))
        #expect(try await site.me().offer?.notes.map(\.code) == (sent ? ["hazard", "access"] : []))
    }

    @Test func aFilesDetailsGoInItsHeaderWithTheNameOfAPlaceNotOnTheMap() async throws {
        let (site, _, uploads) = try await made()
        let item = SiteItem(.photo(title: "Rear door", heading: 90), at: spot, note: "A&B = 100%",
                            choice: SiteChoice(id: "point", label: "Not on the map", spot: true), buildingName: "Pump house")
        _ = try await site.send(item, file: Data([0xFF, 0xD8, 1]))
        let sent = try #require(uploads.sent.first)
        #expect(sent.request.value(forHTTPHeaderField: "Content-Type") == "image/jpeg")
        #expect(sent.request.value(forHTTPHeaderField: "Content-Length") == "3")
        let header = try #require(sent.request.value(forHTTPHeaderField: "X-Sizeup-Doc"))
        #expect(!header.contains(" ") && !header.contains("&"))
        let json = try body(Data(try #require(header.removingPercentEncoding).utf8))
        #expect(json["title"] as? String == "Pump house: Rear door" && json["note"] as? String == "A&B = 100%")
        #expect(json["heading"] as? Double == 90 && json["kind"] as? String == "photo")
    }

    @Test(arguments: [(409, #"{"error":{"code":"site_full"}}"#, SiteRefusal.full), (409, #"{"error":{"code":"building_changed"}}"#, .building),
                      (422, #"{"error":{"code":"bad_file"}}"#, .badFile), (403, #"{"error":{"code":"forbidden"}}"#, .notAllowed),
                      (400, #"{"error":{"code":"bad_request","message":"lat, lon: within 1000 m of the building"}}"#, .tooFar),
                      (400, #"{"error":{"code":"bad_request","message":"kind, lat, lon"}}"#, .other)])
    func aRefusalIsKeptAsWhatItIs(status: Int, answer: String, why: SiteRefusal) async throws {
        let (site, _, uploads) = try await made()
        uploads.say(status, answer)
        let item = SiteItem(.point(SitePointKind("fdc")), at: spot, choice: SiteChoice(id: "abc", label: ""))
        guard case .refused(let said) = try await site.send(item, file: nil) else { return #expect(Bool(false)) }
        #expect(said == why)
    }

    @Test func theDaysLimitWaitsAsLongAsSaid() async throws {
        let (site, _, uploads) = try await made()
        uploads.say(429, #"{"error":{"code":"daily_limit","retry_after_s":600}}"#)
        let item = SiteItem(.point(SitePointKind("fdc")), at: spot, choice: SiteChoice(id: "abc", label: ""))
        guard case .later(let seconds) = try await site.send(item, file: nil) else { return #expect(Bool(false)) }
        #expect(seconds == 600)
    }

    @Test func savedWithNoSignalItTakesOnlyAnObviousBuilding() async throws {
        let (site, line, uploads) = try await made()
        await line.say("/api/v1/site", 200, try data(fixture("Site")))
        _ = try await site.send(SiteItem(.point(SitePointKind("fdc")), at: spot), file: nil)
        #expect((try body(try #require(uploads.sent.first).body)["site"] as? [String: Any])?["choice"] as? String == "b0f1e2d3c4b5a697")

        var near = try fixture("Site")
        var building = try #require(near["building"] as? [String: Any])
        building["match"] = "nearest"
        near["building"] = building
        await line.say("/api/v1/site", 200, try data(near))
        guard case .refused(.building) = try await site.send(SiteItem(.point(SitePointKind("fdc")), at: spot), file: nil) else { return #expect(Bool(false)) }
        // An outline that couldn't be read just now is not "no building".
        near["failed"] = ["building"]
        await line.say("/api/v1/site", 200, try data(near))
        await #expect(throws: HubFailure.busy) { try await site.send(SiteItem(.point(SitePointKind("fdc")), at: spot), file: nil) }
        #expect(uploads.sent.count == 1)
    }

    @Test func onlyWhatChangedIsSentAndAClearedFloorIsSaidSo() async throws {
        let (site, _, uploads) = try await made()
        uploads.say(200, #"{"result":"saved"}"#)
        let change = SiteChange(version: 3, floor: "", note: "By the gate", heading: .some(nil))
        #expect(try await site.change(SiteTarget(.document, "7"), change) == .saved)
        #expect(try await site.change(SiteTarget(.point, "3"), SiteChange(version: 1, floor: "B1", point: spot.point)) == .saved)
        #expect(try await site.remove(SiteTarget(.point, "3"), version: 2) == .saved)
        #expect(uploads.sent.map { "\($0.request.httpMethod!) \($0.request.url!.path)" } == [
            "PUT /api/v1/me/site/documents/7", "PUT /api/v1/me/site/points/3", "DELETE /api/v1/me/site/points/3"])
        let first = try body(uploads.sent[0].body), second = try body(uploads.sent[1].body)
        #expect(Set(first.keys) == ["version", "floor", "note", "heading"] && first["floor"] is NSNull && first["heading"] is NSNull)
        #expect(Set(second.keys) == ["version", "level", "lat", "lon"] && second["level"] as? String == "B1")
        #expect(uploads.sent[2].request.url?.query == "version=2" && uploads.sent[2].body.isEmpty)
    }

    @Test func whatTheHubSaysOfAChange() async throws {
        let (site, line, uploads) = try await made()
        let target = SiteTarget(.point, "3"), change = SiteChange(version: 1, note: "x")
        func both() async throws -> [SiteChangeAnswer] { [try await site.change(target, change), try await site.remove(target, version: 1)] }
        uploads.say(409, #"{"error":{"code":"version_conflict","version":2}}"#)
        #expect(try await both() == [.conflict, .conflict])
        uploads.say(403, #"{"error":{"code":"forbidden"}}"#)
        #expect(try await both() == [.refused(.notAllowed), .refused(.notAllowed)])
        uploads.say(200, #"{"result":"removed"}"#)
        #expect(try await site.change(target, change) == .removed)
        uploads.say(404, #"{"error":{"code":"not_found"}}"#)
        #expect(try await both() == [.removed, .removed])
        // Switched off is not "gone".
        await line.say("/api/v1/meta", 200, try data(meta(false)))
        await #expect(throws: HubFailure.notServed) { try await site.change(target, change) }
    }

    @Test func aChangeWithNoWayThereSaysSo() async throws {
        let (line, _) = (SiteLine(), 0)
        let site = HubSite(line.client()) { _, _ in throw URLError(.notConnectedToInternet) }
        await #expect(throws: HubFailure.unreachable) { try await site.remove(SiteTarget(.point, "3"), version: 1) }
        let slow = HubSite(line.client()) { _, _ in throw URLError(.timedOut) }
        await #expect(throws: HubFailure.busy) { try await slow.change(SiteTarget(.point, "3"), SiteChange(version: 1, note: "x")) }
    }

    @Test(arguments: [true, false]) func onlyTheHubsWordThatOneMayNotAddIsNoOffer(add: Bool) async throws {
        let (site, line, _) = try await made()
        var me: [String: Any] = ["email": "person@example.org", "name": "A Person", "role": "member", "tier": "member", "device_id": "d"]
        await line.say("/api/v1/me", 200, try data(me))
        // (nothing said of it is not "no")
        await #expect(throws: HubFailure.notServed) { try await site.me() }
        me["site_info"] = ["add": add, "point_kinds": [["kind": "fdc", "label": "FDC"]], "document_kinds": []]
        await line.say("/api/v1/me", 200, try data(me))
        let said = try await site.me()
        #expect((said.offer != nil) == add && said.person.count == 64 && !said.person.contains("@"))
    }
}
