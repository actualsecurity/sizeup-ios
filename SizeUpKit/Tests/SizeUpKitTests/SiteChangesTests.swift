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
    /// What the person does while an answer is on its way.
    nonisolated(unsafe) var meanwhile: @MainActor () -> Void = {}

    func me() async throws(HubFailure) -> SiteMe { throw .notServed }
    func record(at _: SitePlace) async throws(HubFailure) -> SiteRecord { try recorded.get() }
    func picture(_: String) async throws(HubFailure) -> Data { throw .notServed }
    func document(_: String) async throws(HubFailure) -> Data { throw .notServed }
    func send(_: SiteItem, file _: Data?) async throws(HubFailure) -> SiteAnswer { throw .notServed }
    func change(_: SiteTarget, _ change: SiteChange) async throws(HubFailure) -> SiteChangeAnswer {
        lock.withLock { _sent.append(change) }
        await MainActor.run { meanwhile() }
        return try answer.get()
    }
    func remove(_: SiteTarget, version: Int) async throws(HubFailure) -> SiteChangeAnswer {
        lock.withLock { _removed.append(version) }
        await MainActor.run { meanwhile() }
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

    @Test func aNotesChangeSendsItsWordsAndKeepsTheirsOnAConflict() async throws {
        let hub = ChangeHub(), changes = SiteChanges(), target = SiteTarget(.note, "5")
        let kind = SiteNoteKind("hazard", name: "Hazard")
        func note(version: Int, text: String, priority: SiteNotePriority) -> SiteRecord.Note {
            .init(id: "5", category: kind, text: text, priority: priority, version: version, canChange: true)
        }
        changes.begin(note(version: 1, text: "Old words", priority: .normal).recorded, at: place)
        changes.edit(target) { $0.note = String(repeating: "a", count: 450) }
        hub.answer = .success(.conflict)
        hub.recorded = .success(SiteRecord(notes: [note(version: 2, text: "Old words", priority: .high)]))
        await changes.save(target, to: hub)
        // (longer than a point's note may be, and not cut to it)
        #expect(changes.edits[target]?.mine.note.count == 450 && changes.edits[target]?.mine.priority == .high)
        hub.answer = .success(.saved)
        await changes.save(target, to: hub)
        #expect(hub.sent.last == SiteChange(version: 2, note: String(repeating: "a", count: 450)) && changes.edits.isEmpty)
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

    @Test func whileItIsOnItsWayItIsNeitherLeftNorChanged() async {
        let hub = ChangeHub(), changes = editing("Mine")
        var seen = 0
        hub.meanwhile = {
            changes.drop(target)
            changes.edit(target) { $0.note = "Typed late" }
            changes.begin(point(version: 9).recorded, at: place)
            #expect(changes.isSending(target) && changes.edits[target]?.mine.note == "Mine" && changes.edits[target]?.item.version == 1)
            seen += 1
        }
        hub.answer = .failure(.busy)
        await changes.save(target, to: hub)
        #expect(!changes.isSending(target) && changes.edits[target]?.mine.note == "Mine")
        // Nor while its removal is.
        await changes.remove(point().recorded, at: place, from: hub)
        #expect(seen == 2 && changes.edits[target] != nil && !changes.isSending(target))
        changes.drop(target)
        #expect(changes.edits.isEmpty)
    }

    @Test func aStraySpaceDoesNotPutAnOldValueBack() async {
        let hub = ChangeHub(), changes = editing("Left of the door ")
        changes.edit(target) { $0.floor = "B1" }
        hub.answer = .success(.conflict)
        hub.recorded = .success(SiteRecord(points: [point(version: 2, note: "Behind the door")]))
        await changes.save(target, to: hub)
        #expect(changes.edits[target]?.mine.note == "Behind the door")
        hub.answer = .success(.saved)
        await changes.save(target, to: hub)
        #expect(hub.sent.last == SiteChange(version: 2, floor: "B1"))
    }

    @Test func theQuestionTellsTwoAlikeApart() {
        let next = SiteRecord.SitePoint(id: "4", kind: SitePointKind("knox_box"), floor: "2", point: place.point, isNearby: true)
        #expect(next.recorded.fullName == "Knox box, floor 2, may be next door")
    }

    @Test func aDocumentLeftWithNoTitleTakesItsKindsName() {
        let photo = SiteRecord.Photo(id: "7", title: "Rear door", point: place.point, heading: 90, version: 2, canChange: true).recorded
        var mine = photo.fields
        (mine.title, mine.heading) = ("  ", nil)
        #expect(SiteChange(mine, of: photo) == SiteChange(version: 2, title: "Photo", heading: .some(nil)))
        #expect(SiteChange(photo.fields, of: photo).isEmpty && photo.name == "Photo: Rear door")
    }
}
