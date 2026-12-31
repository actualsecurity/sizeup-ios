import Foundation
import Testing
@testable import SizeUpKit

// Invented places: one firehouse, and one circle for the area around it.
private let house = Presence.Region(id: "example-1", kind: .firehouse, latitude: 10, longitude: 20, radius: 150)
private let area = Presence.Region(id: "area", kind: .area, latitude: 10, longitude: 20, radius: 3000)
private let inTown = Presence.Fix(latitude: 10.01, longitude: 20, accuracy: 65, speed: nil)
private let atHouse = Presence.Fix(latitude: 10, longitude: 20, accuracy: 20, speed: 0)
private let farOff = Presence.Fix(latitude: 11, longitude: 20, accuracy: 65, speed: nil)

@MainActor private final class Phone: Circles {
    var held: [String: Presence.Region] = [:]
    var records: [String: (inside: Bool, date: Date)] = [:]
    var calls: [String] = []
    private var pipe = AsyncStream<CircleWord>.makeStream()
    func keys() -> [String]? { calls.append("keys"); return held.keys.sorted() }
    func holds(_ region: Presence.Region) -> Bool { held[region.key] == region }
    func add(_ region: Presence.Region, inside: Bool) { held[region.key] = region }
    func remove(_ key: String) { held[key] = nil }
    func said(_ key: String) -> CircleWord? { records[key].map { CircleWord(key: key, inside: $0.inside, date: $0.date) } }
    func words() -> AsyncStream<CircleWord> { calls.append("words"); return pipe.stream }
    func says(_ region: Presence.Region, inside: Bool, at date: Date = .now) { pipe.continuation.yield(CircleWord(key: region.key, inside: inside, date: date)) }
}

@MainActor private final class Mover: Moves {
    var isOn = false, starts = 0
    var moved: @MainActor (Presence.Fix?) -> Void = { _ in }
    func start(_ moved: @escaping @MainActor (Presence.Fix?) -> Void) {
        self.moved = moved
        if !isOn { starts += 1 }
        isOn = true
    }
    func stop() { isOn = false }
}

@MainActor private final class Sent { var reports: [Presence.Report] = [] }

private func temporary() -> URL { FileManager.default.temporaryDirectory.appending(path: "wake-\(UUID()).json") }
@MainActor private func settle() async { for _ in 0..<200 { await Task.yield() } }

@MainActor private func watch(_ phone: Phone, _ mover: Mover, _ sent: Sent, _ log: CheckLog) -> RegionWatch {
    let watch = RegionWatch(file: temporary(), open: { phone }, fixes: { AsyncStream { $0.finish() } }, moves: mover)
    watch.checks = log
    // (the hub takes what is sent)
    watch.news = { [weak watch] in
        guard let report = watch?.report() else { return }
        sent.reports.append(report)
        log.sent(report)
    }
    return watch
}

/// Watching, and iOS has said the phone left everything.
@MainActor private func away(_ phone: Phone, _ watch: RegionWatch) async {
    await watch.start([house, area], home: nil)
    await settle()
    phone.says(house, inside: false)
    phone.says(area, inside: false)
    await settle()
    #expect(watch.report()?.inside == false)
}

@Test @MainActor func aReturnWhoseCircleEventNeverCameIsFoundByTheMoveAndNeverAtAFirehouse() async {
    for fix in [inTown, atHouse] {
        let (phone, mover, sent, log) = (Phone(), Mover(), Sent(), CheckLog(file: temporary()))
        let watch = watch(phone, mover, sent, log)
        await away(phone, watch)
        sent.reports = []
        // (a wake for something else says nothing of the return)
        await watch.moved(fix)
        #expect(sent.reports.map(\.inside) == [true])
        #expect(sent.reports.first?.at != "example-1")
        #expect(log.items.first?.cause == .moved && log.items.first?.found == .inArea)
        // The same again is no news.
        await watch.moved(fix)
        #expect(sent.reports.count == 1 && log.items.first?.cause == .moved)
    }
}

@Test func aMoveFarOffSaysTheAreaWasLeft() {
    var presence = Presence()
    presence.watch([house, area])
    presence.heard(area.key, inside: true)
    presence.saw(farOff, by: .moved)
    #expect(presence.report()?.inside == false)
}

@Test func anOrdinaryWakeStillPutsThePhoneInNoCircle() {
    var presence = Presence()
    presence.watch([house, area])
    presence.heard(house.key, inside: false)
    presence.heard(area.key, inside: false)
    presence.saw(inTown, by: .woken)
    #expect(presence.report()?.inside == false)
}

@Test @MainActor func whatIOSHasOnRecordAfterTheLastFindingIsTakenAndSentAndOlderIsNot() async {
    let (phone, mover, sent, log) = (Phone(), Mover(), Sent(), CheckLog(file: temporary()))
    let watch = watch(phone, mover, sent, log)
    await away(phone, watch)
    sent.reports = []
    // (iOS's words on record are dated: newer is by more than a second)
    try? await Task.sleep(for: .milliseconds(1500))
    phone.records = [area.key: (true, Date(timeIntervalSinceNow: -600))]
    await watch.resume()
    #expect(sent.reports.isEmpty)
    phone.records = [area.key: (true, .now)]
    await watch.resume()
    #expect(sent.reports.map(\.inside) == [true])
}

@Test @MainActor func theCirclesEventsAreListenedForBeforeTheyAreLookedOver() async {
    let (phone, mover, sent, log) = (Phone(), Mover(), Sent(), CheckLog(file: temporary()))
    let watch = watch(phone, mover, sent, log)
    await watch.start([house, area], home: nil)
    await settle()
    #expect(phone.calls.first == "words")
}

@Test @MainActor func movesAreFollowedOnlyWhileThereIsSomethingToWatch() async {
    let (phone, mover, sent, log) = (Phone(), Mover(), Sent(), CheckLog(file: temporary()))
    let watch = watch(phone, mover, sent, log)
    await watch.resume()
    #expect(!mover.isOn)
    await watch.start([house, area], home: nil)
    await watch.resume()
    #expect(mover.isOn && mover.starts == 1)
    await watch.stop()
    #expect(!mover.isOn)
    await watch.moved(inTown)
    #expect(watch.report() == nil && sent.reports.isEmpty && log.items.isEmpty)
    mover.isOn = true
    await watch.tidy()
    #expect(!mover.isOn)
}

@Test @MainActor func theLastChecksAreKeptWithoutAPlaceAndGoWithSigningOut() throws {
    let file = temporary()
    let log = CheckLog(file: file)
    for _ in 0..<(CheckLog.kept + 5) { log.add(.circle, found: .inArea) }
    #expect(log.items.count == CheckLog.kept && log.items[0].id - log.items[CheckLog.kept - 1].id == CheckLog.kept - 1)
    #expect(CheckLog(file: file).items == log.items)
    let kept = String(decoding: try Data(contentsOf: file), as: UTF8.self)
    #expect(!kept.contains("latitude") && !kept.contains("longitude"))
    log.clear()
    #expect(log.items.isEmpty && CheckLog(file: file).items.isEmpty)
}

@Test @MainActor func whatTheHubTookIsMarkedSentOnTheCheckThatFoundIt() {
    let log = CheckLog(file: temporary())
    let report = Presence.Report(inside: true, at: "example-1", forSeconds: 0, ageSeconds: 0)
    log.add(.alert, found: .inArea)
    log.sent(report)
    #expect(log.items.first?.isSent == false)
    let id = log.add(.opened)
    log.sent(report)
    log.found(Check.Found.outOfArea, in: id)
    #expect(log.items.first?.isSent == true && log.items.first?.found == .at("example-1"))
}

// From the review.

private let area2 = Presence.Region(id: "area-2", kind: .area, latitude: 10.005, longitude: 20, radius: 3000)
private let nearHouse = Presence.Fix(latitude: 10, longitude: 20, accuracy: 30, speed: nil)

private func tap(ago: TimeInterval) -> Tap {
    let now = Tap.now
    return Tap(boot: now.boot, clock: now.clock - ago, wall: now.wall.addingTimeInterval(-ago))
}

@MainActor private final class Sky { var fixes: [Presence.Fix] = [] }

/// A phone on screen or not, whose sends the hub takes unless `isDown`.
@MainActor private final class Rig {
    let phone = Phone(), mover = Mover(), sent = Sent(), sky = Sky()
    let log = CheckLog(file: temporary())
    let file = temporary()
    var isDown = false, isOnScreen = false

    func watch() -> RegionWatch {
        let watch = RegionWatch(file: file, open: { [phone] in phone }, fixes: { [sky] in
            let fixes = sky.fixes
            return AsyncStream { out in
                for fix in fixes { out.yield(fix) }
                out.finish()
            }
        }, sleep: { _ in for _ in 0..<50 { await Task.yield() } }, moves: mover)
        watch.checks = log
        watch.isOnScreen = { [weak self] in self?.isOnScreen ?? false }
        watch.news = { [weak self, weak watch] in if let report = watch?.report() { self?.take(report) } }
        return watch
    }

    func take(_ report: Presence.Report) {
        sent.reports.append(report)
        if !isDown { log.sent(report) }
    }
}

/// At the firehouse by iOS's word, which stays on its record: the leaving never comes.
@MainActor private func atHouse(_ rig: Rig) async -> RegionWatch {
    let watch = rig.watch()
    await watch.start([house, area], home: nil)
    await settle()
    rig.phone.records = [house.key: (true, .now), area.key: (true, .now)]
    rig.phone.says(house, inside: true)
    rig.phone.says(area, inside: true)
    await settle()
    #expect(watch.report()?.at == "example-1")
    return watch
}

@Test @MainActor func anInsideFromBeforeThePhoneWasFoundOutsideNeverCountsAfterAMove() async {
    let rig = Rig()
    let watch = await atHouse(rig)
    await watch.moved(farOff)
    #expect(watch.report()?.at == "")
    await watch.moved(nearHouse)
    #expect(watch.report()?.at != "example-1")
}

@Test @MainActor func norAfterAnOpenedLookAndASearch() async {
    let rig = Rig()
    let watch = await atHouse(rig)
    rig.isOnScreen = true
    rig.sky.fixes = [Presence.Fix(latitude: 11, longitude: 20, accuracy: 20)]
    await watch.check()
    #expect(watch.report()?.at == "")
    rig.sky.fixes = [nearHouse]
    _ = await watch.seek {}
    #expect(watch.report()?.at != "example-1")
}

@Test func aLateOutsideOfAnAreaCircleDoesNotOverrideANewerInside() {
    var presence = Presence()
    presence.watch([house, area], at: tap(ago: 1000))
    presence.heard(house.key, inside: false, at: tap(ago: 500))
    presence.heard(area.key, inside: true, at: tap(ago: 10))
    presence.heard(area.key, inside: false, at: tap(ago: 100))
    #expect(presence.report()?.inside == true)
}

@Test func eachRecordOfAPassIsJudgedByWhatWasKnownOfItsOwnCircle() {
    var presence = Presence()
    presence.watch([area, area2], at: tap(ago: 1000))
    presence.heard(area.key, inside: true, at: tap(ago: 100))
    presence.heard(area2.key, inside: true, at: tap(ago: 100))
    _ = presence.recorded(area.key, inside: false, at: tap(ago: 10))
    _ = presence.recorded(area2.key, inside: false, at: tap(ago: 20))
    #expect(presence.report()?.inside == false)
}

@Test @MainActor func aCoarsePositionSettlesTheAreaAndNeverAFirehouse() async {
    let rig = Rig()
    let watch = rig.watch()
    await away(rig.phone, watch)
    // (too old to tell: it may have gone anywhere since)
    await watch.moved(Presence.Fix(latitude: 10.01, longitude: 20, accuracy: 900, speed: nil, age: 100))
    #expect(watch.report()?.inside == false)
    try? await Task.sleep(for: .milliseconds(1500))
    await watch.moved(Presence.Fix(latitude: 10.01, longitude: 20, accuracy: 900, speed: nil, age: 1))
    #expect(watch.report()?.inside == true && watch.report()?.at != "example-1")
    await watch.moved(Presence.Fix(latitude: 11, longitude: 20, accuracy: 3000, speed: nil))
    #expect(watch.report()?.inside == false)
    // (too coarse to tell)
    await watch.moved(Presence.Fix(latitude: 10, longitude: 20, accuracy: 5000, speed: nil))
    #expect(watch.report()?.inside == false)
}

@Test @MainActor func aRecordIsNotCalledACircleAndItsEventMakesItOneOnce() async {
    let rig = Rig()
    let watch = rig.watch()
    await away(rig.phone, watch)
    try? await Task.sleep(for: .milliseconds(1500))
    let (rows, sends, date) = (rig.log.items.count, rig.sent.reports.count, Date.now)
    rig.phone.records = [area.key: (true, date)]
    await watch.resume()
    #expect(rig.log.items.first.map { "\($0.cause)" } == "record")
    rig.phone.says(area, inside: true, at: date)
    await settle()
    #expect(rig.log.items.count == rows + 1 && rig.sent.reports.count == sends + 1)
    #expect(rig.log.items.first.map { "\($0.cause)" } == "circle")
}

@Test @MainActor func oneWakeHasOneRow() async {
    let rig = Rig()
    let watch = rig.watch()
    await away(rig.phone, watch)
    try? await Task.sleep(for: .milliseconds(1500))
    let rows = rig.log.items.count
    let id = rig.log.begin(.alert)
    rig.phone.records = [area.key: (true, .now)]
    await watch.resume()
    rig.log.end(id, watch.report(), isOn: true)
    #expect(rig.log.items.count == rows + 1 && rig.log.items.first?.cause == .alert && rig.log.items.first?.isSent == true)
}

@Test @MainActor func nothingNewToSayIsNoChangeAndAStoppedWakeLeavesNoRow() {
    let log = CheckLog(file: temporary())
    log.add(.circle, found: .inArea)
    log.sent(Presence.Report(inside: true, at: nil, forSeconds: nil, ageSeconds: 0))
    log.add(.refresh, found: .inArea)
    #expect(log.isNoChange(log.items[0]))
    let id = log.begin(.alert)
    log.end(id, nil, isOn: false)
    #expect(log.items.count == 2)
}

@Test @MainActor func whatTheSearchSentIsNotSentAgainByTheNextResume() async {
    let rig = Rig()
    let watch = rig.watch()
    await watch.start([house, area], home: nil)
    rig.isOnScreen = true
    rig.sky.fixes = [inTown]
    _ = await watch.seek { rig.take(watch.report()!) }
    #expect(rig.sent.reports.count == 1)
    await watch.resume()
    #expect(rig.sent.reports.count == 1)
}

@Test @MainActor func oneMoveThatFindsOutThenInSaysNothingOfOut() async {
    let rig = Rig()
    let watch = rig.watch()
    await away(rig.phone, watch)
    rig.phone.says(area, inside: true)
    await settle()
    try? await Task.sleep(for: .milliseconds(1500))
    rig.sent.reports = []
    rig.phone.records = [area.key: (false, .now)]
    await watch.moved(inTown)
    #expect(rig.sent.reports.isEmpty)
}

@Test @MainActor func whatTheHubNeverTookIsStillToBeSentAfterTheAppWasEnded() async {
    let rig = Rig()
    rig.isDown = true
    let first = rig.watch()
    await first.start([house, area], home: nil)
    await settle()
    rig.phone.says(area, inside: true)
    await settle()
    #expect(rig.sent.reports.count == 1)
    rig.isDown = false
    let second = rig.watch()
    await second.resume()
    #expect(rig.sent.reports.count == 2)
    await second.resume()
    #expect(rig.sent.reports.count == 2)
}

private struct Refusing: AreaHub {
    func person() async throws(HubFailure) -> String? { throw .signInNeeded }
    func area() async throws(HubFailure) -> AreaState { throw .signInNeeded }
    func shareArea(_ sharing: AreaSharing, seq: Int, age: TimeInterval) async throws(HubFailure) -> AreaAnswer { throw .signInNeeded }
    func reportArea(_ report: Presence.Report, seq: Int) async throws(HubFailure) -> AreaAnswer { throw .signInNeeded }
    func homeFirehouse() async throws(HubFailure) -> String? { throw .signInNeeded }
}

@Test @MainActor func aSignInTheHubEndedTakesTheListWithIt() async {
    let log = CheckLog(file: temporary())
    log.add(.circle, found: .inArea)
    _ = try? await CheckedHub(Refusing(), log: log).area()
    #expect(log.items.isEmpty)
}

@Test func aMissedLeavingIsStillTakenFromTheRecordAfterAnArrivalOnlyALookSaw() {
    var presence = Presence()
    presence.watch([house, area], at: tap(ago: 1000))
    presence.heard(house.key, inside: false, at: tap(ago: 500))
    presence.heard(area.key, inside: true, at: tap(ago: 500))
    presence.saw(Presence.Fix(latitude: 10, longitude: 20, accuracy: 20, speed: 0), at: tap(ago: 100))
    #expect(presence.report()?.at == "example-1")
    let isTaken = presence.recorded(house.key, inside: false, at: tap(ago: 10))
    #expect(isTaken && presence.report()?.at == "")
}

@Test func aCoarsePositionThatCannotTellChangesNoCircle() {
    let other = Presence.Region(id: "area-b", kind: .area, latitude: 10.06, longitude: 20, radius: 3000)
    var presence = Presence()
    presence.watch([house, area, other], at: tap(ago: 1000))
    presence.heard(house.key, inside: false, at: tap(ago: 500))
    presence.heard(other.key, inside: false, at: tap(ago: 500))
    presence.heard(area.key, inside: true, at: tap(ago: 500))
    // (surely out of the first area, and no telling of the other)
    let isSettled = presence.sawArea(Presence.Fix(latitude: 10.04, longitude: 20, accuracy: 900, speed: nil))
    #expect(!isSettled && presence.report()?.inside == true)
}
