import Foundation
import Testing
@testable import SizeUpKit

private func listed() throws -> [SiteDocument] {
    guard case .known(let documents) = try surroundings().documents else { Issue.record("not known"); return [] }
    return documents
}

private let jpeg = Data([0xFF, 0xD8, 0xFF, 1, 2, 3])

/// A store in a folder of its own, against a hub that answers every request the same way.
private struct Desk {
    let root = URL.temporaryDirectory.appending(path: "documents-\(UUID().uuidString)")
    let store: DocumentStore

    init(_ hub: FakeHub = FakeHub(200, jpeg, type: "image/jpeg")) { store = DocumentStore(client: hub.client(), root: root) }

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
    #expect(try await desk.store.file(of: listed()[0], call: "1042", isOpen: true) == Data("%PDF-1.7".utf8))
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
