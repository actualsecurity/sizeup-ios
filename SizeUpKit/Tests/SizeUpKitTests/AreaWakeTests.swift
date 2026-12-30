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
    func says(_ region: Presence.Region, inside: Bool) { pipe.continuation.yield(CircleWord(key: region.key, inside: inside, date: .now)) }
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
    watch.news = { [weak watch] in if let report = watch?.report() { sent.reports.append(report) } }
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

@Test @MainActor func theLastThirtyChecksAreKeptWithoutAPlaceAndGoWithSigningOut() throws {
    let file = temporary()
    let log = CheckLog(file: file)
    for _ in 0..<35 { log.add(.circle, found: .inArea) }
    #expect(log.items.count == 30 && log.items.first?.id == 35 && log.items.last?.id == 6)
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
