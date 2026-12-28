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

    private var _person = "d1"
    var person: String { get { lock.withLock { _person } } set { lock.withLock { _person = newValue } } }
    func me() async throws(HubFailure) -> SiteMe { SiteMe(person: person, offer: try offered.get()) }
    func record(at _: SitePlace) async throws(HubFailure) -> SiteRecord { SiteRecord() }
    func change(_: SiteTarget, _: SiteChange) async throws(HubFailure) -> SiteChangeAnswer { throw .notServed }
    func remove(_: SiteTarget, version _: Int) async throws(HubFailure) -> SiteChangeAnswer { throw .notServed }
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

private let offer = SiteOffer(points: [SitePointKind("elevator", label: "Elevator")], documents: [.photo, floorPlan])

/// Signed in, and the hub has already said who that is. Each person's sign-in has a name of its own.
@MainActor private func additions(_ hub: FakeSiteHub, _ shelf: SiteShelf, as owner: String = "d1") -> SiteAdditions {
    hub.person = owner
    if shelf.who()?.device != owner { shelf.keep(.init(device: owner, person: owner, offer: offer, lost: shelf.who()?.lost ?? [:])) }
    let additions = SiteAdditions(hub: hub, shelf: shelf, pause: { _ in 0 })
    additions.signedIn(as: owner)
    return additions
}

private func point(_ name: String, at seconds: Double) -> SiteItem {
    SiteItem(.point(SitePointKind("fdc")), at: place, floor: name, added: Date(timeIntervalSince1970: seconds))
}

@MainActor struct SiteAdditionsTests {
    @Test func choosingAnotherPlaceKeepsWhatWasTypedAndDropsTheBuilding() throws {
        let hub = FakeSiteHub(), shelf = shelf()
        defer { shelf.empty() }
        let first = additions(hub, shelf)
        var draft = SiteDraft(.photo, at: place)
        draft.choice = SiteChoice(id: "old", label: "100 Example Ave")
        first.begin(draft)
        first.attach(Data([1, 2, 3]), to: draft.id) { $0.heading = 90 }
        first.edit(.photo) { ($0.title, $0.note) = ("Rear door", "By the gate") }
        let there = Point(latitude: 41.51, longitude: -73.5)
        let new = try #require(first.relocate(.photo, to: there))
        #expect(new.point == there && new.address.isEmpty)

        // Kept so, also with no signal and the app closed.
        let kept = try #require(additions(hub, shelf).drafts[.photo])
        #expect(kept.id == draft.id && kept.place == new && kept.spot == there && kept.choice == nil)
        #expect(kept.title == "Rear door" && kept.note == "By the gate" && kept.heading == 90 && kept.hasFile)
    }

    @Test func aFewStepsAwayItIsStillThatAddress() {
        var from = place
        from.call = "1042"
        let step = from.moved(to: Point(latitude: 41.5002, longitude: -73.5))
        #expect(step.address == "100 Example Ave" && step.call == "1042")
        let far = from.moved(to: Point(latitude: 41.51, longitude: -73.5), address: "200 Example Ave")
        #expect(far.address == "200 Example Ave" && far.call == nil)
    }

    @Test func onlyAPinWellOffIsLookedAtAndOnlyABuildingItIsInIsOffered() {
        func at(_ north: Double, _ east: Double) -> Point { Point(latitude: 41.5 + north, longitude: -73.5 + east) }
        let mine = SiteChoice(id: "mine", label: "100 Example Ave")
        // About 22 m by 17 m round the place.
        let building = SiteBuilding(match: .inside, outline: [[at(-0.0001, -0.0001), at(-0.0001, 0.0001), at(0.0001, 0.0001), at(0.0001, -0.0001)]], choices: [mine])
        #expect(building.metres(to: place.point) == 0)
        var draft = SiteDraft(.point, at: place)
        draft.choice = mine
        #expect(!draft.isOff(building))
        draft.spot = at(0.0003, 0)                      // 22 m from its wall
        #expect(!draft.isOff(building) && !draft.isBeyondReach)
        draft.spot = at(0.0006, 0)
        #expect(draft.isOff(building))
        draft.spot = at(0.009, 0)                       // a kilometre
        #expect(draft.isBeyondReach)

        let next = SiteChoice(id: "next", label: "200 Example Ave")
        #expect(draft.otherBuilding(at: SiteBuilding(match: .inside, choices: [next])) == next)
        #expect(draft.otherBuilding(at: SiteBuilding(match: .inside, choices: [mine])) == nil)
        #expect(draft.otherBuilding(at: SiteBuilding(match: .nearest, choices: [next])) == nil)
    }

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

    private func reopened(_ hub: FakeSiteHub, _ shelf: SiteShelf) -> SiteAdditions { additions(hub, shelf) }

    @Test func aNoteNeedsOnlyItsWords() async throws {
        let hub = FakeSiteHub(), shelf = shelf()
        defer { shelf.empty() }
        hub.offered = .success(SiteOffer(points: [], documents: [], notes: [SiteNoteKind("access", name: "Access"), SiteNoteKind("hazard", name: "Hazard")]))
        let additions = additions(hub, shelf)
        await additions.look()
        additions.begin(SiteDraft(.note, at: place))
        #expect(additions.drafts[.note]?.isBegun == false)
        #expect(throws: HubFailure.unexpected) { try additions.save(.note) }
        additions.edit(.note) { $0.note = "Invented words." }
        // Kept through a closed app, and taken out again it does not come back.
        #expect(reopened(hub, shelf).drafts[.note]?.note == "Invented words.")
        additions.edit(.note) { $0.note = " " }
        #expect(reopened(hub, shelf).drafts[.note] == nil)
        additions.edit(.note) { $0.note = "Invented words." }
        try additions.save(.note)
        let item = try #require(additions.waiting.first)
        // (a hazard unless another is picked, at normal)
        #expect(item.what == .note(SiteNoteKind("hazard", name: "Hazard"), .normal) && item.spot == nil && item.note == "Invented words.")
        #expect(!(await additions.sendAll()))
        #expect(hub.tries == [item.id] && additions.waiting.isEmpty)
    }

    @Test func hazardsStandFirstThenByPriority() {
        let hazard = SiteNoteKind("hazard", name: "Hazard"), other = SiteNoteKind("other", name: "Other")
        let record = SiteRecord(notes: [.init(id: "1", category: other, text: "a", priority: .low), .init(id: "2", category: other, text: "b", priority: .high),
                                        .init(id: "3", category: hazard, text: "c", priority: .low)])
        #expect(record.notes.map(\.id) == ["3", "2", "1"] && !record.isEmpty)
    }

    @Test func whatAnEarlierVersionKeptStillOpens() throws {
        let old = try JSONDecoder().decode(SiteOffer.self, from: Data(#"{"points":[],"documents":[],"plans":true}"#.utf8))
        #expect(old.notes.isEmpty)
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
        hub.failure = .unexpected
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
        await additions.look()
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
        // Someone else signs in: it is neither sent nor removed without a word.
        let theirs = additions(hub, shelf, as: "d2")
        await theirs.sendAll()
        #expect(hub.tries.isEmpty && theirs.waiting.isEmpty && theirs.others == 1 && theirs.asksAboutOthers)
        theirs.keepOthers()
        #expect(!additions(hub, shelf, as: "d2").asksAboutOthers)
        #expect(try shelf.contents().items.count == 1)
        theirs.discardOthers()
        #expect(theirs.others == 0)
        #expect(try shelf.contents().items.isEmpty)
    }

    @Test func theSamePersonOnANewSignInKeepsEverything() async throws {
        let hub = FakeSiteHub(), shelf = shelf()
        defer { shelf.empty() }
        let before = additions(hub, shelf)
        try before.add(point("one", at: 1))
        before.begin(SiteDraft(.point, at: place))
        before.edit(.point) { $0.kind = SitePointKind("fdc") }
        // Revoked, and signed in again with no signal: the hub calls the phone something else now.
        before.signedOut()
        hub.offered = .failure(.unreachable)
        let after = SiteAdditions(hub: hub, shelf: shelf, pause: { _ in 0 })
        after.signedIn(as: "new-device")
        await after.look()
        #expect(after.waiting.isEmpty && !after.mayAdd)
        #expect(try shelf.contents().items.count == 1)
        hub.offered = .success(offer)
        await after.look()
        #expect(after.waiting.count == 1 && after.drafts[.point]?.kind?.code == "fdc" && after.others == 0)
        await after.sendAll()
        #expect(hub.got.count == 1)
    }

    @Test func whatIsBegunOutlivesTheAppAndIsSavedOnce() async throws {
        let hub = FakeSiteHub(), shelf = shelf()
        defer { shelf.empty() }
        let first = additions(hub, shelf)
        var draft = SiteDraft(.photo, at: place)
        first.begin(draft)
        #expect(shelf.drafts().isEmpty)
        first.attach(Data([1, 2]), to: draft.id) { $0.heading = 90 }
        first.edit(.photo) { $0.title = "Rear door" }
        // The app is ended, and opened again.
        let second = additions(hub, shelf)
        draft = try #require(second.drafts[.photo])
        #expect(draft.title == "Rear door" && draft.heading == 90 && draft.place == place)
        #expect(second.file(of: draft) == Data([1, 2]))
        try second.save(.photo)
        #expect(second.drafts.isEmpty && second.waiting.map(\.id) == [draft.id] && shelf.drafts().isEmpty)
        // Ended between the item being kept and the draft being cleared.
        try shelf.keep(draft, file: Data([1, 2]))
        #expect(additions(hub, shelf).drafts.isEmpty && shelf.drafts().isEmpty)
    }

    @Test func aPictureThatComesLateDoesNotLandOnAnotherBuilding() throws {
        let shelf = shelf()
        defer { shelf.empty() }
        let additions = additions(FakeSiteHub(), shelf)
        let first = SiteDraft(.photo, at: place)
        additions.begin(first)
        // (the library is still at it when the person starts on another building)
        additions.begin(SiteDraft(.photo, at: SitePlace(Point(latitude: 41.6, longitude: -73.6), address: "200 Example Ave")))
        #expect(!additions.attach(Data([1]), to: first.id))
        #expect(additions.drafts[.photo]?.hasFile == false && shelf.drafts().isEmpty)
    }

    private final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_000_000) }

    @Test func whatCanNoLongerBeSentIsShownForAWeekAndThenGoes() async throws {
        let hub = FakeSiteHub(), shelf = shelf(), clock = Clock()
        defer { shelf.empty() }
        _ = additions(hub, shelf)
        func open() -> SiteAdditions {
            let additions = SiteAdditions(hub: hub, shelf: shelf, pause: { _ in 0 }, now: { clock.now })
            additions.signedIn(as: "d1")
            return additions
        }
        let first = open()
        try first.add(point("one", at: 1))
        first.begin(SiteDraft(.point, at: place))
        first.edit(.point) { $0.kind = SitePointKind("fdc") }
        // Not offered at all is nobody's permission taken away.
        hub.offered = .failure(.notServed)
        await first.look()
        #expect(!first.isLost && !first.mayAdd)
        hub.offered = .success(nil)
        await first.sendAll()
        #expect(first.isLost && first.stopped == .mayNotAdd && hub.tries.isEmpty)
        #expect(throws: HubFailure.notAllowed) { try first.save(.point) }
        clock.now += 6 * 86400
        let sixth = open()
        #expect(sixth.isLost && sixth.waiting.count == 1 && sixth.drafts.count == 1)
        await sixth.look()
        clock.now += 2 * 86400
        let eighth = open()
        // With no signal nothing is removed: only on the hub's word, said now.
        hub.offered = .failure(.unreachable)
        await eighth.look()
        #expect(eighth.waiting.count == 1 && eighth.drafts.count == 1)
        hub.offered = .success(nil)
        await eighth.look()
        #expect(eighth.waiting.isEmpty && eighth.drafts.isEmpty)
        #expect(try shelf.contents().items.isEmpty && shelf.drafts().isEmpty)
    }

    @Test func permissionGivenBackLosesNothingHoweverLateTheAppIsOpened() async throws {
        let hub = FakeSiteHub(), shelf = shelf(), clock = Clock()
        defer { shelf.empty() }
        _ = additions(hub, shelf)
        func open() -> SiteAdditions {
            let additions = SiteAdditions(hub: hub, shelf: shelf, pause: { _ in 0 }, now: { clock.now })
            additions.signedIn(as: "d1")
            return additions
        }
        let first = open()
        try first.add(point("one", at: 1))
        first.begin(SiteDraft(.point, at: place))
        first.edit(.point) { $0.kind = SitePointKind("fdc") }
        hub.offered = .success(nil)
        await first.look()
        // Given back, and the app next opened on day eight.
        hub.offered = .success(offer)
        clock.now += 8 * 86400
        let eighth = open()
        #expect(eighth.waiting.count == 1 && eighth.drafts.count == 1)
        await eighth.look()
        #expect(!eighth.isLost && eighth.waiting.count == 1 && eighth.drafts.count == 1)
    }

    @Test func aRetakenPhotoLeavesADraftThatCanStillBeSaved() throws {
        let hub = FakeSiteHub(), shelf = shelf()
        defer { shelf.empty() }
        let first = additions(hub, shelf)
        let draft = SiteDraft(.photo, at: place)
        first.begin(draft)
        first.attach(Data([1]), to: draft.id)
        first.edit(.photo) { $0.title = "Rear door" }
        // "Retake", and the app ended with the camera open.
        first.attach(nil, to: draft.id)
        let next = additions(hub, shelf)
        #expect(next.drafts[.photo]?.hasFile == false && next.drafts[.photo]?.title == "Rear door")
        // And one whose picture is simply not there any more.
        next.attach(Data([2]), to: draft.id)
        try FileManager.default.removeItem(at: shelf.folder.appending(path: "draft-\(draft.id)/file"))
        #expect(additions(hub, shelf).drafts[.photo]?.hasFile == false)
    }

    @Test func signingOutRemovesWhatIsTheirsAndNobodyElses() throws {
        let shelf = shelf()
        defer { shelf.empty() }
        let theirs = additions(FakeSiteHub(), shelf, as: "d2")
        try theirs.add(point("theirs", at: 1))
        theirs.signedOut()
        let mine = additions(FakeSiteHub(), shelf)
        try mine.add(SiteItem(.plan(floorPlan, title: "Ground floor"), at: place), file: Data([1]))
        mine.begin(SiteDraft(.point, at: place))
        mine.edit(.point) { $0.kind = SitePointKind("fdc") }
        mine.forget()
        #expect(mine.waiting.isEmpty && mine.drafts.isEmpty && shelf.drafts().isEmpty)
        #expect(try shelf.contents().items.map(\.floor) == ["theirs"])
        #expect(throws: HubFailure.signInNeeded) { try mine.add(point("late", at: 2)) }
    }

    @Test func whatWaitsIsListedByTheBuildingNotTheStreetsName() throws {
        let shelf = shelf()
        defer { shelf.empty() }
        let additions = additions(FakeSiteHub(), shelf)
        let street = SitePlace(Point(latitude: 41.5, longitude: -73.5), address: "Example Ave")
        try additions.add(SiteItem(.point(SitePointKind("fdc")), at: street))
        #expect(additions.waiting(at: SitePlace(Point(latitude: 41.501, longitude: -73.5), address: "Example Ave")).count == 1)
        #expect(additions.waiting(at: SitePlace(Point(latitude: 41.6, longitude: -73.5), address: "Example Ave")).isEmpty)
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
        let first = SiteAdditions(hub: hub, shelf: shelf)
        first.signedIn(as: "d1")
        #expect(!first.mayAdd)
        await first.look()
        #expect(first.offer?.points.map(\.code) == ["elevator"] && first.offer?.plans == [floorPlan])
        hub.offered = .failure(.unreachable)
        func again(_ device: String) -> SiteAdditions {
            let additions = SiteAdditions(hub: hub, shelf: shelf)
            additions.signedIn(as: device)
            return additions
        }
        let second = again("d1")
        #expect(second.mayAdd)
        await second.look()
        #expect(second.mayAdd)
        // (not to another sign-in, until the hub has said who that is)
        #expect(!again("d2").mayAdd)
        hub.offered = .success(nil)
        await second.look()
        #expect(!second.mayAdd && !again("d1").mayAdd)
    }

    @Test func aPermissionTakenShowsWhileTheAppStaysInFront() async throws {
        let hub = FakeSiteHub(), additions = additions(hub, shelf())
        let following = Task { await additions.follow(every: .milliseconds(20)) }
        defer { following.cancel() }
        func until(_ mayAdd: Bool) async -> Bool {
            for _ in 0..<500 where additions.mayAdd != mayAdd { try? await Task.sleep(for: .milliseconds(10)) }
            return additions.mayAdd == mayAdd
        }
        #expect(await until(true))
        hub.offered = .success(nil)
        #expect(await until(false))
        hub.offered = .success(offer)
        #expect(await until(true))
    }

    @Test func aRefusalAsksAgainAtOnce() async throws {
        let hub = FakeSiteHub(), additions = additions(hub, shelf())
        let following = Task { await additions.follow(every: .seconds(600)) }
        defer { following.cancel() }
        try await Task.sleep(for: .milliseconds(100))
        hub.offered = .success(nil)
        additions.askAgain()
        for _ in 0..<500 where additions.mayAdd { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(!additions.mayAdd)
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

@MainActor struct SiteKeepingTests {
    private final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_000_000) }

    @Test func switchedOffSaysSoAndTakesNothing() async throws {
        let hub = FakeSiteHub(), shelf = shelf()
        defer { shelf.empty() }
        let first = additions(hub, shelf)
        try first.add(point("one", at: 1))
        hub.offered = .failure(.notServed)
        await first.sendAll()
        #expect(first.stopped == .off && !first.isLost && first.waiting.count == 1)
        hub.offered = .success(offer)
        await first.look()
        #expect(first.stopped == nil)
    }

    @Test func aPhotoBeingTakenAgainIsStillUnfinishedWork() throws {
        let hub = FakeSiteHub(), shelf = shelf()
        defer { shelf.empty() }
        let first = additions(hub, shelf)
        let draft = SiteDraft(.photo, at: place)
        first.begin(draft)
        first.attach(Data([1]), to: draft.id)
        first.attach(nil, to: draft.id)
        #expect(first.drafts[.photo]?.isBegun == true && first.unsent == 1)
        #expect(additions(hub, shelf).drafts[.photo]?.isBegun == true)
    }

    @Test func aWeekNotHeardOfStartsTheWeekOver() async throws {
        let hub = FakeSiteHub(), shelf = shelf(), clock = Clock()
        defer { shelf.empty() }
        _ = additions(hub, shelf)
        let first = SiteAdditions(hub: hub, shelf: shelf, pause: { _ in 0 }, now: { clock.now })
        first.signedIn(as: "d1")
        try first.add(point("one", at: 1))
        hub.offered = .success(nil)
        await first.look()
        // Given back and taken away again while the app was not opened.
        clock.now += 30 * 86400
        await first.look()
        #expect(first.isLost && first.waiting.count == 1 && first.removed == 0)
        // Still not allowed, and heard so along the way: then it goes.
        clock.now += 4 * 86400
        await first.look()
        clock.now += 4 * 86400
        await first.look()
        #expect(first.waiting.isEmpty && first.removed == 1)
    }

    @Test func whatIsLeftOnThePhoneIsCountedForTheSignInScreen() throws {
        let shelf = shelf()
        defer { shelf.empty() }
        let first = additions(FakeSiteHub(), shelf)
        try first.add(point("one", at: 1))
        first.signedOut()
        #expect(first.left == 1)
        first.signedIn(as: "d1")
        #expect(first.left == 0)
    }

    @Test func sayingWhichBuildingSendsItOn() async throws {
        let hub = FakeSiteHub(), shelf = shelf()
        defer { shelf.empty() }
        hub.answer = .refused(.building)
        let first = additions(hub, shelf)
        let item = point("one", at: 1)
        try first.add(item)
        await first.sendAll()
        #expect(first.waiting.first?.refusal == .building)
        hub.answer = .taken
        first.file(item.id, under: SiteChoice(id: "point", label: "Not on the map", spot: true), named: "Pump house")
        await first.sendAll()
        #expect(first.waiting.isEmpty)
        #expect(hub.got[item.id]?.item.choice?.id == "point" && hub.got[item.id]?.item.buildingName == "Pump house")
    }
}

@MainActor struct SiteBeforeSaveTests {
    @Test func saveWaitsForTheReadAndNeverForASignal() {
        let building = SiteBuilding(match: .nearest, choices: [])
        #expect(!SiteLookup.reading.allowsSave(nil) && SiteLookup.unchecked.allowsSave(nil))
        #expect(!SiteLookup.known(building).allowsSave(nil) && SiteLookup.known(building).allowsSave(SiteChoice(id: "a", label: "")))
    }

    @Test func busyNeverGivesUp() async throws {
        let hub = FakeSiteHub(), shelf = shelf()
        defer { shelf.empty() }
        hub.failure = .busy
        let first = additions(hub, shelf)
        try first.add(point("one", at: 1))
        for _ in 0..<(SiteAdditions.tries + 3) { #expect(await first.sendAll()) }
        #expect(first.gaveUp.isEmpty && first.waiting.count == 1)
        hub.failure = nil
        await first.sendAll()
        #expect(first.waiting.isEmpty)
    }

    @Test func aPinTooFarIsMovedAndGoes() async throws {
        let hub = FakeSiteHub(), shelf = shelf()
        defer { shelf.empty() }
        hub.answer = .refused(.tooFar)
        let first = additions(hub, shelf)
        let item = point("one", at: 1)
        try first.add(item)
        await first.sendAll()
        #expect(first.waiting.first?.refusal == .tooFar)
        hub.answer = .taken
        first.move(item.id, to: Point(latitude: 41.5001, longitude: -73.5))
        await first.sendAll()
        #expect(hub.got[item.id]?.item.spot?.latitude == 41.5001)
    }

    @Test func aPictureThatCannotBeWrittenIsToldAtOnce() throws {
        let hub = FakeSiteHub(), shelf = shelf()
        defer { shelf.empty() }
        let first = additions(hub, shelf)
        let draft = SiteDraft(.photo, at: place)
        first.begin(draft)
        try FileManager.default.createDirectory(at: shelf.folder, withIntermediateDirectories: true)
        // (something in the way, as a full phone is)
        let inTheWay = shelf.folder.appending(path: "draft-\(draft.id)")
        try Data().write(to: inTheWay)
        first.attach(Data([1]), to: draft.id)
        #expect(first.notKept == [draft.id] && first.drafts[.photo]?.hasFile == true)
        try FileManager.default.removeItem(at: inTheWay)
        first.attach(Data([1]), to: draft.id)
        #expect(first.notKept.isEmpty)
    }
}
