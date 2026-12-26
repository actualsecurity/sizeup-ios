import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import SizeUpKit

private final class FakeSiteHub: SiteHub, @unchecked Sendable {
    private let lock = NSLock()
    private var _offered: Result<SiteOffer?, HubFailure> = .success(SiteOffer(points: [SitePointKind("elevator", label: "Elevator")], documents: [.photo, floorPlan]))
    private var _failure: HubFailure?
    private var _answer = SiteAnswer.taken
    private var _isAnswerLost = false
    private var _got: [String: (item: SiteItem, file: Data?)] = [:]
    private var _tries: [String] = []

    private var _failing: [String: HubFailure] = [:]
    /// By the item's floor, which these tests use as a name.
    var failing: [String: HubFailure] { get { lock.withLock { _failing } } set { lock.withLock { _failing = newValue } } }

    var offered: Result<SiteOffer?, HubFailure> { get { lock.withLock { _offered } } set { lock.withLock { _offered = newValue } } }
    var failure: HubFailure? { get { lock.withLock { _failure } } set { lock.withLock { _failure = newValue } } }
    var answer: SiteAnswer { get { lock.withLock { _answer } } set { lock.withLock { _answer = newValue } } }
    /// Takes it, and the answer never gets back.
    var isAnswerLost: Bool { get { lock.withLock { _isAnswerLost } } set { lock.withLock { _isAnswerLost = newValue } } }
    var got: [String: (item: SiteItem, file: Data?)] { lock.withLock { _got } }
    var tries: [String] { lock.withLock { _tries } }

    func offer() async throws(HubFailure) -> SiteOffer? { try offered.get() }
    func record(at _: SitePlace) async throws(HubFailure) -> SiteRecord { SiteRecord() }
    func picture(_: String) async throws(HubFailure) -> Data { throw .notServed }
    func document(_: String) async throws(HubFailure) -> Data { throw .notServed }

    func send(_ item: SiteItem, file: Data?) async throws(HubFailure) -> SiteAnswer {
        if let failure = failure ?? failing[item.floor] { throw failure }
        lock.withLock {
            _tries.append(item.id)
            if case .taken = _answer { _got[item.id] = (item, file) }
        }
        if isAnswerLost { throw .unreachable }
        return answer
    }
}

private let floorPlan = SiteDocumentKind("floor_plan", name: "Floor plan")
private let place = SitePlace(Point(latitude: 41.5, longitude: -73.5), address: "100 Example Ave")

private func shelf() -> SiteShelf { SiteShelf(folder: FileManager.default.temporaryDirectory.appending(path: "site-\(UUID().uuidString)")) }

@MainActor private func additions(_ hub: FakeSiteHub, _ shelf: SiteShelf, as owner: String = "d1") -> SiteAdditions {
    let additions = SiteAdditions(hub: hub, shelf: shelf, pause: { _ in 0 })
    additions.signedIn(as: owner)
    return additions
}

@MainActor struct SiteAdditionsTests {
    @Test func whatIsAddedOutlivesTheAppAndGoesOnce() async throws {
        let hub = FakeSiteHub(), shelf = shelf()
        defer { shelf.empty() }
        hub.failure = .unreachable
        let first = additions(hub, shelf)
        try first.add(SiteItem(.photo(title: "Rear door", heading: 45), at: place), file: Data([1, 2, 3]))
        try first.add(SiteItem(.point(SitePointKind("gas_shutoff")), at: place, floor: "B1"))
        #expect(await first.sendAll())
        #expect(first.waiting.count == 2)

        // The app was closed, and opened again with signal.
        hub.failure = nil
        let second = additions(hub, shelf)
        #expect(second.waiting.map(\.name) == ["Photo: Rear door", "Gas shutoff"])
        #expect(!(await second.sendAll()))
        #expect(second.waiting.isEmpty && second.sent == 2)
        #expect(hub.got.count == 2 && hub.tries.count == 2)
        #expect(hub.got.values.compactMap(\.file) == [Data([1, 2, 3])])
        #expect(try shelf.contents().items.isEmpty)
    }

    @Test func aLostAnswerIsSentAgainUnderTheSameKey() async throws {
        let hub = FakeSiteHub(), shelf = shelf()
        defer { shelf.empty() }
        hub.isAnswerLost = true
        let additions = additions(hub, shelf)
        try additions.add(SiteItem(.point(SitePointKind("fdc")), at: place))
        #expect(await additions.sendAll())
        #expect(additions.waiting.count == 1)
        hub.isAnswerLost = false
        #expect(!(await additions.sendAll()))
        #expect(hub.tries.count == 2 && Set(hub.tries).count == 1 && hub.got.count == 1)
    }

    @Test func aRefusedOneIsKeptUntilThePersonSays() async throws {
        let hub = FakeSiteHub(), shelf = shelf()
        defer { shelf.empty() }
        hub.answer = .refused(.full)
        let additions = additions(hub, shelf)
        try additions.add(SiteItem(.point(SitePointKind("fdc")), at: place))
        await additions.sendAll()
        await additions.sendAll()
        #expect(additions.waiting.map(\.refusal) == [.full] && hub.tries.count == 1)
        hub.answer = .taken
        additions.retry(additions.waiting[0].id)
        await additions.sendAll()
        #expect(additions.waiting.isEmpty && hub.got.count == 1)
    }

    private func point(_ name: String, at seconds: Double) -> SiteItem {
        SiteItem(.point(SitePointKind("fdc")), at: place, floor: name, added: Date(timeIntervalSince1970: seconds))
    }

    private func photo(_ name: String, at seconds: Double) -> SiteItem {
        SiteItem(.photo(title: name, heading: nil), at: place, floor: name, added: Date(timeIntervalSince1970: seconds))
    }

    @Test func oneDamagedItemHoldsBackNoneOfTheOthersAndCanBeDiscarded() async throws {
        let hub = FakeSiteHub(), shelf = shelf()
        defer { shelf.empty() }
        let additions = additions(hub, shelf)
        try additions.add(point("good", at: 1))
        for (name, json) in [("broken", "{"), ("later", #"{"id":"later","what":{"video":{}}}"#)] {
            try FileManager.default.createDirectory(at: shelf.folder.appending(path: name), withIntermediateDirectories: true)
            try Data(json.utf8).write(to: shelf.folder.appending(path: "\(name)/item.json"))
        }
        await additions.sendAll()
        #expect(hub.got.count == 1)
        #expect(additions.unreadable == ["broken", "later"])
        #expect(FileManager.default.fileExists(atPath: shelf.folder.appending(path: "later/item.json").path))
        additions.discard("broken")
        #expect(additions.unreadable == ["later"])
    }

    @Test func aPhoneThatWontLetItBeReadIsNotTakenForAnEmptyOne() throws {
        let shelf = shelf()
        defer { shelf.empty() }
        let item = point("good", at: 1)
        try shelf.put(item, file: nil)
        let json = shelf.folder.appending(path: "\(item.id)/item.json").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: json)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: json) }
        #expect(throws: CocoaError.self) { try shelf.contents() }
    }

    @Test func aPictureThatIsGoneHoldsBackNothing() async throws {
        let hub = FakeSiteHub(), shelf = shelf()
        defer { shelf.empty() }
        let additions = additions(hub, shelf)
        let lost = photo("lost", at: 1)
        try additions.add(lost, file: Data([1]))
        try additions.add(photo("kept", at: 2), file: Data([2]))
        try FileManager.default.removeItem(at: shelf.folder.appending(path: "\(lost.id)/file"))
        #expect(!(await additions.sendAll()))
        #expect(hub.got.values.map(\.item.floor) == ["kept"])
        #expect(additions.waiting.map(\.id) == [lost.id] && additions.fileGone == [lost.id])
    }

    @Test func aPictureThatCantBeReadNowIsTriedAgainAndTheRestGoOn() async throws {
        let hub = FakeSiteHub(), shelf = shelf()
        defer { shelf.empty() }
        let additions = additions(hub, shelf)
        let locked = photo("locked", at: 1)
        try additions.add(locked, file: Data([1]))
        try additions.add(photo("kept", at: 2), file: Data([2]))
        let file = shelf.folder.appending(path: "\(locked.id)/file").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file)
        #expect(await additions.sendAll())
        #expect(hub.got.values.map(\.item.floor) == ["kept"] && additions.fileGone.isEmpty)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file)
        #expect(!(await additions.sendAll()))
        #expect(hub.got.count == 2)
    }

    @Test func oneThatKeepsBeingCutOffHoldsBackNoneOfTheOthers() async throws {
        let hub = FakeSiteHub(), shelf = shelf()
        defer { shelf.empty() }
        hub.failing = ["big": .busy]
        let additions = additions(hub, shelf)
        try additions.add(photo("big", at: 1), file: Data([1]))
        try additions.add(photo("small", at: 2), file: Data([2]))
        #expect(await additions.sendAll())
        #expect(hub.got.values.map(\.item.floor) == ["small"] && additions.waiting.map(\.floor) == ["big"])
    }

    /// A hub that calls a cut-off transfer "unreachable" must not stop the others for good either.
    @Test func oneThatDidNotGetThroughGoesAfterTheOthersNextTime() async throws {
        let hub = FakeSiteHub(), shelf = shelf()
        defer { shelf.empty() }
        hub.failing = ["big": .unreachable]
        let additions = additions(hub, shelf)
        try additions.add(photo("big", at: 1), file: Data([1]))
        try additions.add(photo("small", at: 2), file: Data([2]))
        await additions.sendAll()
        #expect(hub.got.values.map(\.item.floor) == ["small"])
    }

    @Test func pointsGoBeforePhotosAndPlans() async throws {
        let hub = FakeSiteHub(), shelf = shelf()
        defer { shelf.empty() }
        let additions = additions(hub, shelf)
        let items = [photo("photo", at: 1), SiteItem(.plan(floorPlan, title: "Plan"), at: place, added: Date(timeIntervalSince1970: 2)), point("point", at: 3)]
        for item in items { try additions.add(item, file: item.floor == "point" ? nil : Data([1])) }
        await additions.sendAll()
        #expect(hub.tries == [items[2].id, items[0].id, items[1].id])
    }

    @Test func oneToldToComeLaterWaitsAndTheRestGo() async throws {
        let hub = FakeSiteHub(), shelf = shelf()
        defer { shelf.empty() }
        let additions = additions(hub, shelf)
        hub.answer = .later(seconds: 3600)
        try additions.add(point("one", at: 1))
        #expect(!(await additions.sendAll()))
        #expect(additions.held.count == 1 && additions.waiting.map(\.refusal) == [nil])
        hub.answer = .taken
        try additions.add(point("two", at: 2))
        await additions.sendAll()
        #expect(hub.got.values.map(\.item.floor) == ["two"] && additions.waiting.map(\.floor) == ["one"])
    }

    @Test func nothingIsRememberedOfOneThatIsGoneOrStopped() async throws {
        let hub = FakeSiteHub(), shelf = shelf()
        defer { shelf.empty() }
        let additions = additions(hub, shelf)
        hub.answer = .later(seconds: 3600)
        let discarded = point("discarded", at: 1)
        try additions.add(discarded)
        await additions.sendAll()
        #expect(additions.holds.count == 1)
        additions.discard(discarded.id)
        #expect(additions.holds.isEmpty && additions.held.isEmpty)

        // Cut off once, then taken, or refused.
        for answer in [SiteAnswer.taken, .refused(.full)] {
            hub.failure = .busy
            try additions.add(point("again", at: 2))
            await additions.sendAll()
            #expect(additions.misses.count == 1)
            hub.failure = nil
            hub.answer = answer
            await additions.sendAll()
            #expect(additions.misses.isEmpty && additions.holds.isEmpty)
        }
    }

    @Test func theHubIsAskedWhoThisIsBeforeEverySend() async throws {
        let hub = FakeSiteHub(), shelf = shelf()
        defer { shelf.empty() }
        let additions = additions(hub, shelf)
        try additions.add(point("one", at: 1))
        // The sign-in ended: nothing is uploaded, and it says why.
        for (answer, why) in [(Result<SiteOffer?, HubFailure>.failure(.signInNeeded), SiteAdditions.Stop.signIn), (.success(nil), .mayNotAdd)] {
            hub.offered = answer
            await additions.sendAll()
            #expect(hub.tries.isEmpty && additions.stopped == why && additions.waiting.count == 1 && additions.tried.isEmpty)
        }
        // No signal: waits, and is never given up for it.
        hub.offered = .failure(.unreachable)
        for _ in 0..<20 { #expect(await additions.sendAll()) }
        #expect(hub.tries.isEmpty && additions.gaveUp.isEmpty)
        hub.offered = .success(SiteOffer(points: [SitePointKind("fdc")], documents: []))
        await additions.sendAll()
        #expect(hub.got.count == 1 && additions.stopped == nil)
    }

    @Test func oneThatKeepsFailingIsLeftForThePersonAndKept() async throws {
        let hub = FakeSiteHub(), shelf = shelf()
        defer { shelf.empty() }
        hub.failure = .busy
        let additions = additions(hub, shelf)
        try additions.add(point("one", at: 1))
        let id = additions.waiting[0].id
        for turn in 1...SiteAdditions.tries {
            #expect(await additions.sendAll() == (turn < SiteAdditions.tries))
        }
        #expect(additions.gaveUp == [id] && additions.waiting.count == 1)
        hub.failure = nil
        await additions.sendAll()
        #expect(hub.got.isEmpty)
        additions.retry(id)
        await additions.sendAll()
        #expect(hub.got.count == 1 && additions.gaveUp.isEmpty && additions.tried.isEmpty)
    }

    @Test func afterAFailureItIsLeftLongerEachTime() async throws {
        #expect((1..<SiteAdditions.tries).map(SiteAdditions.pause) == [10, 30, 90, 270])
        let hub = FakeSiteHub(), shelf = shelf()
        defer { shelf.empty() }
        hub.failure = .busy
        let additions = SiteAdditions(hub: hub, shelf: shelf)
        additions.signedIn(as: "d1")
        try additions.add(point("one", at: 1))
        await additions.sendAll()
        hub.failure = nil
        #expect(await additions.sendAll())
        #expect(hub.tries.isEmpty && additions.holds.count == 1)
    }

    @Test func nobodyElsesSignInSendsIt() async throws {
        let hub = FakeSiteHub(), shelf = shelf()
        defer { shelf.empty() }
        let mine = additions(hub, shelf, as: "d1")
        try mine.add(SiteItem(.point(SitePointKind("fdc")), at: place))
        // The sign-in ran out: nothing is sent, nothing is lost.
        mine.signedOut()
        await mine.sendAll()
        #expect(hub.tries.isEmpty && mine.waiting.isEmpty)
        mine.signedIn(as: "d1")
        #expect(mine.waiting.count == 1)
        // Someone else signs in.
        let theirs = additions(hub, shelf, as: "d2")
        await theirs.sendAll()
        #expect(hub.tries.isEmpty && theirs.waiting.isEmpty)
        #expect(try shelf.contents().items.isEmpty)
    }

    @Test func signingOutRemovesIt() throws {
        let shelf = shelf()
        defer { shelf.empty() }
        let additions = additions(FakeSiteHub(), shelf)
        try additions.add(SiteItem(.plan(floorPlan, title: "Ground floor"), at: place), file: Data([1]))
        additions.forget()
        #expect(additions.waiting.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: shelf.folder.path))
        #expect(throws: HubFailure.signInNeeded) { try additions.add(SiteItem(.point(SitePointKind("fdc")), at: place)) }
    }

    @Test func aHalfWrittenOneIsNotSent() throws {
        let shelf = shelf()
        defer { shelf.empty() }
        try FileManager.default.createDirectory(at: shelf.folder.appending(path: "new-abc"), withIntermediateDirectories: true)
        try Data([1]).write(to: shelf.folder.appending(path: "new-abc/file"))
        #expect(try shelf.contents().items.isEmpty)
    }

    @Test func whatIsOfferedIsRememberedWhereThereIsNoSignal() async {
        let hub = FakeSiteHub(), shelf = shelf()
        defer { shelf.empty() }
        let first = additions(hub, shelf)
        #expect(!first.mayAdd)
        await first.look()
        #expect(first.offer?.points.map(\.code) == ["elevator"] && first.offer?.plans == [floorPlan])
        hub.offered = .failure(.unreachable)
        let second = additions(hub, shelf)
        #expect(second.mayAdd)
        await second.look()
        #expect(second.mayAdd)
        // (not to another person)
        #expect(!additions(hub, shelf, as: "d2").mayAdd)
        hub.offered = .success(nil)
        await second.look()
        #expect(!second.mayAdd && !additions(hub, shelf).mayAdd)
    }

    @Test func aHubWithoutItOffersNothing() async {
        let shelf = shelf()
        defer { shelf.empty() }
        let none = SiteAdditions(hub: nil, shelf: shelf)
        none.signedIn(as: "d1")
        await none.look()
        #expect(!none.mayAdd)
    }
}

struct SiteRuleTests {
    @Test func theDirectionIsKeptWithinACircleAndNamed() {
        #expect(Heading.normal(-90) == 270 && Heading.normal(360) == 0 && Heading.normal(725) == 5)
        #expect([0, 22, 23, 90, 180, 270, 337, 338].map { Heading.name($0) } == ["N", "N", "NE", "E", "S", "W", "NW", "N"])
        // Held upright, facing north, east, south and west; then lying flat.
        #expect([(-1.0, 0.0), (0, 1), (1, 0), (0, -1)].map { Heading.camera(m31: $0.0, m32: $0.1) } == [0, 90, 180, 270])
        #expect(Heading.camera(m31: 0.1, m32: 0.1) == nil)
    }

    @Test func whatIsTypedIsCutToWhatTheHubKeeps() {
        let item = SiteItem(.photo(title: String(repeating: "t", count: 200), heading: -45), at: place, floor: "  2  ", note: String(repeating: "n", count: 400))
        #expect(item.floor == "2" && item.note.count == 300)
        #expect(item.what == .photo(title: String(repeating: "t", count: 80), heading: 315))
    }

    @Test func kindsGoByTheHubsNamesAndAnUnknownOneIsStillNamed() {
        #expect([SitePointKind("standpipe_connection"), SitePointKind("fdc"), SitePointKind("drone_pad"), SitePointKind("fdc", label: "Siamese")]
            .map(\.name) == ["Standpipe connection", "FDC", "Drone Pad", "Siamese"])
    }

    @Test func everyDocumentHasATitleAndItsSpotIsApartFromItsBuilding() {
        let door = Point(latitude: 41.6, longitude: -73.6)
        let photo = SiteItem(.photo(title: " ", heading: nil), at: place, spot: door)
        let plan = SiteItem(.plan(floorPlan, title: ""), at: place)
        #expect(photo.sentTitle == "Photo" && plan.sentTitle == "Floor plan" && plan.name == "Floor plan")
        #expect(photo.spot == door && photo.place.point == place.point && plan.spot == nil)
        // The hub takes only a lower-case UUID as a key.
        #expect(photo.id.wholeMatch(of: /[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}/) != nil)
    }

    /// A picture as a camera writes it: turned on its side, with where and when it was taken.
    private func camera(width: Int, height: Int) throws -> Data {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.3, green: 0.5, blue: 0.2, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let made = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(made, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 41.5, kCGImagePropertyGPSLatitudeRef: "N",
                                            kCGImagePropertyGPSLongitude: 73.5, kCGImagePropertyGPSLongitudeRef: "W"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:01:02 03:04:05", kCGImagePropertyExifUserComment: "Example"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Example Maker", kCGImagePropertyTIFFModel: "Example Camera"],
        ] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return made as Data
    }

    private func properties(_ data: Data) throws -> [String: Any] {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any])
    }

    @Test func aPictureGoesSmallerUprightAndWithNothingOfTheCameras() throws {
        let original = try camera(width: 4000, height: 3000)
        #expect(try properties(original)[kCGImagePropertyGPSDictionary as String] != nil)
        let sent = try #require(SitePicture.jpeg(original))
        let facts = try properties(sent)
        #expect(facts[kCGImagePropertyPixelWidth as String] as? Int == 2304)
        #expect(facts[kCGImagePropertyPixelHeight as String] as? Int == 3072)
        #expect(facts[kCGImagePropertyGPSDictionary as String] == nil)
        #expect(facts[kCGImagePropertyTIFFDictionary as String] == nil)
        let text = String(decoding: sent, as: UTF8.self)
        #expect(!text.contains("Example") && !text.contains("2026:01:02"))
    }

    @Test func aSmallPictureIsNotBlownUp() throws {
        let facts = try properties(try #require(SitePicture.jpeg(try camera(width: 640, height: 480))))
        #expect(facts[kCGImagePropertyPixelHeight as String] as? Int == 640)
        #expect(SitePicture.jpeg(Data("not a picture".utf8)) == nil)
    }

    @Test func scannedPagesBecomeOnePDF() throws {
        let pdf = try #require(SitePicture.pdf([try camera(width: 1000, height: 800), try camera(width: 1000, height: 800)]))
        let document = try #require(CGDataProvider(data: pdf as CFData).flatMap(CGPDFDocument.init))
        #expect(document.numberOfPages == 2)
        #expect(SitePicture.pdf([]) == nil && SitePicture.pdf([Data()]) == nil)
    }
}
