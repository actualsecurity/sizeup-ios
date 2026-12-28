import Foundation
import HTTPTypes
import OpenAPIRuntime
import Testing
@testable import SizeUpKit

private func listed() throws -> [SiteDocument] {
    guard case .known(let documents) = try surroundings().documents else { Issue.record("not known"); return [] }
    return documents
}

/// The example's floor plan, said to be so many bytes.
private func sheet(of bytes: Int) throws -> SiteDocument {
    var documents = try #require(try fixture("SizeUp")["documents"] as? [[String: Any]])
    documents[0]["bytes"] = bytes
    guard case .known(let listed) = try surroundings(["documents": documents]).documents else { throw HubFailure.unexpected }
    return listed[0]
}

private let jpeg = Data([0xFF, 0xD8, 0xFF, 1, 2, 3])

/// A store in a folder of its own, against a hub that answers every request the same way.
private struct Desk {
    let root = URL.temporaryDirectory.appending(path: "documents-\(UUID().uuidString)")
    let store: DocumentStore

    init(_ hub: FakeHub = FakeHub(200, jpeg, type: "image/jpeg")) { store = DocumentStore(client: hub.client(), root: root) }

    init(_ line: Line) { store = DocumentStore(client: HubClient(hub: hub, credential: FixedToken("a-token"), transport: line), root: root) }

    var kept: [String] {
        let all = FileManager.default.enumerator(atPath: root.path)?.compactMap { $0 as? String } ?? []
        return all.filter { $0.contains("/") }.sorted()
    }
}

@Test func theSpecsExampleDocumentsRead() throws {
    let documents = try listed()
    #expect(documents.map(\.kindName) == ["Floor plan", "Photo"])
    #expect(documents[0].isPDF && documents[0].pages == 3 && documents[0].firstPage == 2 && documents[0].hasPagePictures)
    #expect(!documents[1].isPDF && documents[1].firstPage == 1 && documents[1].floor == nil)
}

@Test func aPageIsAskedForOnceAndKeptForItsCall() async throws {
    let fake = FakeHub(200, jpeg, type: "image/jpeg"), desk = Desk(fake), plan = try listed()[0]
    #expect(try await desk.store.page(2, of: plan, call: "1042", isOpen: true) == jpeg)
    let asked = try #require(await fake.asked)
    #expect(asked.path == "/api/v1/documents/12/pages/2" && asked.headerFields[.authorization] == "Bearer a-token")
    #expect(desk.kept == ["c1042/c12-1764547200-p2.jpg"])
    // (the copy answers, with no hub at all)
    #expect(try await desk.store.page(2, of: plan, call: "1042", isOpen: true) == jpeg)
}

@Test func theFileIsKeptAsItCame() async throws {
    let desk = Desk(FakeHub(200, Data("%PDF-1.7".utf8), type: "application/pdf"))
    #expect(try await desk.store.file(of: sheet(of: 8), call: "1042", isOpen: true) == Data("%PDF-1.7".utf8))
    #expect(desk.kept == ["c1042/c12-1764547200-file"])
}

@Test func aCallThatClosesTakesItsCopiesWithIt() async throws {
    let desk = Desk(), plan = try listed()[0]
    await desk.store.keep(calls: ["1042", "1043"])
    _ = try await desk.store.page(1, of: plan, call: "1042", isOpen: true)
    _ = try await desk.store.page(1, of: plan, call: "1043", isOpen: true)
    await desk.store.keep(calls: ["1043"])
    #expect(desk.kept == ["c1043/c12-1764547200-p1.jpg"])
}

@Test func nothingOfAClosedCallStaysAfterLooking() async throws {
    let desk = Desk()
    _ = try await desk.store.page(1, of: listed()[0], call: "1042", isOpen: false)
    #expect(desk.kept == ["passing/c12-1764547200-p1.jpg"])
    await desk.store.doneLooking()
    #expect(desk.kept.isEmpty)
}

@Test func aDocumentOpensWithNoCallAndNothingOfItIsKept() async throws {
    let desk = Desk(), plan = try listed()[0]
    #expect(try await desk.store.page(2, of: plan, call: nil, isOpen: false) == jpeg)
    // (no call to keep it for, whatever is said of one being open)
    _ = try await desk.store.page(1, of: plan, call: nil, isOpen: true)
    #expect(desk.kept == ["passing/c12-1764547200-p1.jpg", "passing/c12-1764547200-p2.jpg"])
    await desk.store.keep(calls: ["1042"])
    await desk.store.doneLooking()
    #expect(desk.kept.isEmpty)
}

@Test func aDocumentNoLongerListedOrSinceChangedIsDropped() async throws {
    let desk = Desk(), documents = try listed()
    for document in documents { _ = try await desk.store.page(1, of: document, call: "1042", isOpen: true) }
    await desk.store.keep([documents[1]], of: "1042")
    #expect(desk.kept == ["c1042/c15-1764547200-p1.jpg"])
}

@Test func signingOutAndTheNextLaunchLeaveNothing() async throws {
    let desk = Desk(), plan = try listed()[0]
    _ = try await desk.store.page(1, of: plan, call: "1042", isOpen: true)
    await desk.store.wipe()
    #expect(desk.kept.isEmpty)
    _ = try await desk.store.page(1, of: plan, call: "1042", isOpen: true)
    _ = DocumentStore(client: nil, root: desk.root)
    #expect(desk.kept.isEmpty)
}

@Test(arguments: [(404, HubFailure.notServed), (503, .busy), (401, .signInNeeded)])
func aRefusedDocumentIsNotKept(status: Int, failure: HubFailure) async throws {
    let desk = Desk(FakeHub(status, Data(#"{"error":{"code":"x","message":"y"}}"#.utf8))), plan = try listed()[0]
    await #expect(throws: failure) { try await desk.store.page(1, of: plan, call: "1042", isOpen: true) }
    #expect(desk.kept.isEmpty)
}

@Test func anIdIsNeverAFolder() {
    #expect(DocumentStore.safe("../../x") == "c______x")
}

/// A line to the hub that answers in turn, each answer's pieces as the test lets them through.
private actor Line: ClientTransport {
    struct Answer {
        var status = 200
        var headers: HTTPFields = [.contentType: "application/pdf"]
        var pieces: AsyncThrowingStream<ArraySlice<UInt8>, any Error>
    }

    private var answers: [Answer]
    private(set) var asked: [HTTPRequest] = []

    init(_ answers: [Answer]) { self.answers = answers }

    func send(_ request: HTTPRequest, body _: HTTPBody?, baseURL _: URL, operationID _: String) async throws -> (HTTPResponse, HTTPBody?) {
        asked.append(request)
        let answer = answers.removeFirst()
        return (HTTPResponse(status: .init(code: answer.status), headerFields: answer.headers),
                HTTPBody(answer.pieces, length: .unknown, iterationBehavior: .single))
    }
}

private let whole = Data("%PDF-1.7 the whole sheet".utf8)

private func answer(_ bytes: Data, status: Int = 200, ends: Bool = true, fails: Bool = false, range: String? = nil, length: Int? = nil) -> Line.Answer {
    let (pieces, send) = AsyncThrowingStream<ArraySlice<UInt8>, any Error>.makeStream()
    send.yield(ArraySlice(bytes))
    if fails { send.finish(throwing: URLError(.networkConnectionLost)) } else if ends { send.finish() }
    var headers: HTTPFields = [.contentType: "application/pdf", .eTag: "\"v1\""]
    headers[.contentRange] = range
    headers[.contentLength] = length.map { String($0) }
    return Line.Answer(status: status, headers: headers, pieces: pieces)
}

@Test(arguments: [true, false]) func aDownloadGivenUpPartWayIsNeverTakenForTheDocument(isPage: Bool) async throws {
    // (the first answer says nothing of its length and never ends: only the cancel ends it, and with no error)
    let line = Line([answer(whole.prefix(8), ends: false), answer(whole)]), desk = Desk(line), plan = try sheet(of: whole.count)
    let looking = Task {
        try await isPage ? desk.store.page(1, of: plan, call: "1042", isOpen: true) : desk.store.file(of: plan, call: "1042", isOpen: true)
    }
    while await line.asked.isEmpty { await Task.yield() }
    try await Task.sleep(for: .milliseconds(200))
    looking.cancel()
    await #expect(throws: (any Error).self) { try await looking.value }
    #expect(!desk.kept.contains(isPage ? "c1042/c12-1764547200-p1.jpg" : "c1042/c12-1764547200-file"))
}

@Test(arguments: [true, false]) func lessThanWasSaidIsRefused(saysItsLength: Bool) async throws {
    let desk = Desk(Line([answer(whole.prefix(8), length: saysItsLength ? whole.count : nil)]))
    let plan = try sheet(of: saysItsLength ? 8 : whole.count)
    await #expect(throws: HubFailure.unreachable) { try await desk.store.file(of: plan, call: "1042", isOpen: true) }
    #expect(!desk.kept.contains("c1042/c12-1764547200-file"))
}

@Test func aCutDownloadGoesOnFromWhereItStopped() async throws {
    let rest = whole.dropFirst(8)
    let line = Line([answer(whole.prefix(8), fails: true, length: whole.count),
                     answer(Data(rest), status: 206, range: "bytes 8-\(whole.count - 1)/\(whole.count)")])
    let desk = Desk(line), plan = try sheet(of: whole.count)
    await #expect(throws: HubFailure.unreachable) { try await desk.store.file(of: plan, call: "1042", isOpen: true) }
    #expect(desk.kept == ["c1042/c12-1764547200-file.part", "c1042/c12-1764547200-file.tag"])
    let parts = Parts()
    #expect(try await desk.store.file(of: plan, call: "1042", isOpen: true) { parts.add($0) } == whole)
    let second = await line.asked[1]
    #expect(second.headerFields[.range] == "bytes=8-" && second.headerFields[.ifRange] == "\"v1\"")
    #expect(parts.all.last == 1 && desk.kept == ["c1042/c12-1764547200-file"])
}

@Test func aDocumentChangedSinceStartsAgain() async throws {
    let line = Line([answer(Data("old old ".utf8), fails: true), answer(whole, length: whole.count)])
    let desk = Desk(line), plan = try sheet(of: whole.count)
    await #expect(throws: HubFailure.unreachable) { try await desk.store.file(of: plan, call: "1042", isOpen: true) }
    #expect(try await desk.store.file(of: plan, call: "1042", isOpen: true) == whole)
}

private final class Parts: @unchecked Sendable {
    private let lock = NSLock()
    private var parts: [Double] = []
    var all: [Double] { lock.withLock { parts } }
    func add(_ part: Double) { lock.withLock { parts.append(part) } }
}
