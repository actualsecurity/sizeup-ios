import Foundation
import Testing
@testable import SizeUpKit

private final class ChangeHub: SiteHub, @unchecked Sendable {
    private let lock = NSLock()
    private var _answer: Result<SiteChangeAnswer, HubFailure> = .success(.saved)
    private var _record: Result<SiteRecord, HubFailure> = .success(SiteRecord())
    private var _sent: [SiteChange] = []
    private var _removed: [Int] = []
    var answer: Result<SiteChangeAnswer, HubFailure> { get { lock.withLock { _answer } } set { lock.withLock { _answer = newValue } } }
    var recorded: Result<SiteRecord, HubFailure> { get { lock.withLock { _record } } set { lock.withLock { _record = newValue } } }
    var sent: [SiteChange] { lock.withLock { _sent } }
    var removed: [Int] { lock.withLock { _removed } }

    func me() async throws(HubFailure) -> SiteMe { throw .notServed }
    func record(at _: SitePlace) async throws(HubFailure) -> SiteRecord { try recorded.get() }
    func picture(_: String) async throws(HubFailure) -> Data { throw .notServed }
    func document(_: String) async throws(HubFailure) -> Data { throw .notServed }
    func send(_: SiteItem, file _: Data?) async throws(HubFailure) -> SiteAnswer { throw .notServed }
    func change(_: SiteTarget, _ change: SiteChange) async throws(HubFailure) -> SiteChangeAnswer {
        lock.withLock { _sent.append(change) }
        return try answer.get()
    }
    func remove(_: SiteTarget, version: Int) async throws(HubFailure) -> SiteChangeAnswer {
        lock.withLock { _removed.append(version) }
        return try answer.get()
    }
}

private let place = SitePlace(Point(latitude: 41.5, longitude: -73.5), address: "100 Example Ave")
private let target = SiteTarget(.point, "3")

private func point(version: Int = 1, floor: String = "1", note: String = "Left of the door", canChange: Bool = true) -> SiteRecord.SitePoint {
    .init(id: "3", kind: SitePointKind("knox_box"), floor: floor, note: note, point: place.point, version: version, canChange: canChange)
}

@MainActor private func editing(_ note: String) -> SiteChanges {
    let changes = SiteChanges()
    changes.begin(point().recorded, at: place)
    changes.edit(target) { $0.note = note }
    return changes
}

@MainActor struct SiteChangesTests {
    @Test func aConflictSaysWhatItIsNowAndSendsNothingMoreByItself() async throws {
        let hub = ChangeHub(), changes = editing("Right of the door")
        hub.answer = .success(.conflict)
        hub.recorded = .success(SiteRecord(points: [point(version: 2, floor: "2", note: "Behind the door")]))
        await changes.save(target, to: hub)
        let edit = try #require(changes.edits[target])
        #expect(edit.before?.floor == "1" && edit.item.fields.note == "Behind the door" && edit.item.version == 2)
        // What was typed stays; what wasn't is theirs, and is not sent back over them.
        #expect(edit.mine.note == "Right of the door" && edit.mine.floor == "2")
        #expect(hub.sent.count == 1)
        hub.answer = .success(.saved)
        await changes.save(target, to: hub)
        #expect(hub.sent.last == SiteChange(version: 2, note: "Right of the door") && changes.edits.isEmpty)
    }

    @Test func aConflictThatCantBeReadKeepsTheOldVersion() async {
        let hub = ChangeHub(), changes = editing("Mine")
        hub.answer = .success(.conflict)
        hub.recorded = .failure(.unreachable)
        await changes.save(target, to: hub)
        #expect(changes.edits[target]?.problem == .conflictUnread && changes.edits[target]?.mine.note == "Mine")
        await changes.save(target, to: hub)
        #expect(hub.sent.map(\.version) == [1, 1])
        // Nor is it "gone" where part of the place couldn't be read.
        hub.recorded = .success(SiteRecord(isPartial: true))
        await changes.save(target, to: hub)
        #expect(changes.edits[target] != nil && changes.goneName == nil)
    }

    @Test func oneThatIsGoneIsSaidAndTakenOff() async {
        let hub = ChangeHub(), changes = editing("Mine")
        hub.answer = .success(.removed)
        await changes.save(target, to: hub)
        #expect(changes.edits.isEmpty && changes.gone == [target] && changes.goneName == "Knox box")
    }

    @Test func refusedIsSaidAndNothingTypedIsLost() async {
        let hub = ChangeHub(), changes = editing("Mine")
        hub.answer = .success(.refused(.notAllowed))
        await changes.save(target, to: hub)
        #expect(changes.edits[target]?.problem == .refused(.notAllowed) && changes.edits[target]?.mine.note == "Mine")
        await changes.remove(point().recorded, at: place, from: hub)
        #expect(changes.removals[target]?.problem == .refused(.notAllowed) && changes.gone.isEmpty)
    }

    @Test func withNoSignalNothingIsKeptToSendLater() async {
        let hub = ChangeHub(), changes = editing("Mine")
        hub.answer = .failure(.unreachable)
        await changes.save(target, to: hub)
        #expect(changes.edits[target]?.problem == .noSignal && changes.edits[target]?.mine.note == "Mine")
        await changes.remove(point().recorded, at: place, from: hub)
        #expect(changes.removals[target]?.problem == .noSignal && changes.gone.isEmpty)
        // The signal is back: nothing goes until the person says so again.
        hub.answer = .success(.saved)
        changes.read(SiteRecord(points: [point()]))
        #expect(hub.sent.count == 1 && hub.removed == [1] && changes.edits[target]?.isChanged == true)
    }

    @Test func aRemovalOfOneThatChangedAsksAgain() async throws {
        let hub = ChangeHub(), changes = SiteChanges()
        hub.answer = .success(.conflict)
        hub.recorded = .success(SiteRecord(points: [point(version: 4, note: "Moved inside")]))
        await changes.remove(point().recorded, at: place, from: hub)
        let removal = try #require(changes.removals[target])
        #expect(removal.isConflict && removal.item.fields.note == "Moved inside" && hub.removed == [1])
        hub.answer = .success(.saved)
        await changes.remove(removal.item, at: place, from: hub)
        #expect(hub.removed == [1, 4] && changes.gone == [target] && changes.removals.isEmpty && changes.goneName == nil)
    }

    @Test func aFreshReadingCatchesUpBeforeAnythingIsSent() {
        let changes = editing("Mine")
        changes.read(SiteRecord(points: [point(version: 2, floor: "3")]))
        #expect(changes.edits[target]?.before != nil && changes.edits[target]?.mine.floor == "3" && changes.edits[target]?.mine.note == "Mine")
        // It already says what was typed, as after an answer that got lost: nothing left to do.
        changes.read(SiteRecord(points: [point(version: 3, floor: "3", note: "Mine")]))
        #expect(changes.edits.isEmpty)
    }

    @Test func aDocumentLeftWithNoTitleTakesItsKindsName() {
        let photo = SiteRecord.Photo(id: "7", title: "Rear door", point: place.point, heading: 90, version: 2, canChange: true).recorded
        var mine = photo.fields
        (mine.title, mine.heading) = ("  ", nil)
        #expect(SiteChange(mine, of: photo) == SiteChange(version: 2, title: "Photo", heading: .some(nil)))
        #expect(SiteChange(photo.fields, of: photo).isEmpty && photo.name == "Photo: Rear door")
    }
}
