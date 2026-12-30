import Foundation
import Testing
@testable import SizeUpKit

// Invented places: one firehouse, and one circle for the area around it.
private let house = Presence.Region(id: "example-1", kind: .firehouse, latitude: 10, longitude: 20, radius: 150)
private let area = Presence.Region(id: "area", kind: .area, latitude: 10, longitude: 20, radius: 3000)
/// Indoors: worse than 50 m, speed unknown. Surely in the area, not surely in the firehouse's circle.
private let indoors = Presence.Fix(latitude: 10, longitude: 20, accuracy: 148, speed: nil, age: 0)
private let coarseIn = Presence.Fix(latitude: 10.0009, longitude: 20, accuracy: 90, speed: 0, age: 0)
private let still = Presence.Fix(latitude: 10, longitude: 20, accuracy: 100, speed: 0, age: 0)

/// iOS's circles. Its events are read once: a reader that was cancelled ends the stream for good, as `CLMonitor` does.
@MainActor private final class Phone: Circles {
    var held: [String: Presence.Region] = [:]
    var records: [String: Bool] = [:]
    var readers = 0
    private var pipe = AsyncStream<CircleWord>.makeStream()
    func keys() -> [String]? { held.keys.sorted() }
    func holds(_ region: Presence.Region) -> Bool { held[region.key] == region }
    var assumed: [String] = []
    func add(_ region: Presence.Region, inside: Bool) {
        held[region.key] = region
        if inside { assumed.append(region.key) }
    }
    func remove(_ key: String) { (held[key], records[key]) = (nil, nil) }
    var dates: [String: Date] = [:]
    func said(_ key: String) -> CircleWord? { records[key].map { CircleWord(key: key, inside: $0, date: dates[key] ?? .now) } }
    func words() -> AsyncStream<CircleWord> { readers += 1; return pipe.stream }
    func says(_ region: Presence.Region, inside: Bool, at date: Date = .now) { pipe.continuation.yield(CircleWord(key: region.key, inside: inside, date: date)) }
}

/// The phone's fixes, and the seconds of a search, none of them really.
@MainActor private final class Sky {
    var fixes: [Presence.Fix] = []
    var seconds = 0, news = 0, streams = 0, ended = 0
    var isOnScreen = true
    var each: (Int) async -> Void = { _ in }
}

@MainActor private func watch(_ phone: Phone, _ sky: Sky) -> RegionWatch {
    let watch = RegionWatch(file: FileManager.default.temporaryDirectory.appending(path: "watch-\(UUID()).json"),
                            open: { phone },
                            fixes: {
                                sky.streams += 1
                                return AsyncStream { out in
                                    for fix in sky.fixes { out.yield(fix) }
                                    out.onTermination = { _ in Task { @MainActor in sky.ended += 1 } }
                                }
                            },
                            sleep: { _ in
                                sky.seconds += 1
                                await sky.each(sky.seconds)
                                for _ in 0..<50 { await Task.yield() }
                            })
    watch.isOnScreen = { sky.isOnScreen }
    watch.news = { sky.news += 1 }
    return watch
}

@MainActor private func settle() async { for _ in 0..<200 { await Task.yield() } }
/// Until it is so, or a few seconds: a word of iOS's gets there by tasks of its own.
@MainActor private func until(_ so: () -> Bool) async { for _ in 0..<800 where !so() { try? await Task.sleep(for: .milliseconds(10)) } }

@Test @MainActor func offAndOnSeveralTimesNoWordOfACircleIsLost() async {
    let (phone, sky) = (Phone(), Sky())
    let watch = watch(phone, sky)
    for _ in 0..<3 {
        await watch.start([house, area], home: nil)
        await watch.stop()
        #expect(phone.held.isEmpty && watch.report() == nil)
    }
    await watch.start([house, area], home: nil)
    await settle()
    phone.says(area, inside: true)
    phone.says(house, inside: true)
    await settle()
    #expect(phone.held.count == 2 && phone.readers == 1)
    #expect(watch.report()?.at == "example-1")
    #expect(sky.news == 2)
}

@Test @MainActor func nothingIsSaidOfAWordThatComesAfterOff() async {
    let (phone, sky) = (Phone(), Sky())
    let watch = watch(phone, sky)
    await watch.start([house, area], home: nil)
    await watch.stop()
    phone.says(house, inside: true)
    await settle()
    #expect(watch.report() == nil && sky.news == 0)
}

@Test @MainActor func whatIOSHasOnRecordIsAskedForAtEveryStartAndResume() async {
    let (phone, sky) = (Phone(), Sky())
    let watch = watch(phone, sky)
    await watch.start([house, area], home: nil)
    #expect(watch.report() == nil)
    phone.records = [house.key: true, area.key: true]
    await watch.resume()
    #expect(watch.report()?.at == "example-1")
}

@Test @MainActor func aSearchTakesAPoorFixForInTheAreaAndNeverForAFirehouse() async {
    let (phone, sky) = (Phone(), Sky())
    let watch = watch(phone, sky)
    await watch.start([house, area], home: nil)
    sky.fixes = [indoors]
    var told: [Presence.Report] = []
    let gaveUp = await watch.seek { told.append(watch.report()!) }
    #expect(told.map(\.inside) == [true])
    #expect(told.first?.at == nil)
    // (it went on looking for a firehouse to tell of, the whole minute)
    #expect(gaveUp && sky.seconds == RegionWatch.searchSeconds)
    await settle()
    // (one stream after another, none left open)
    #expect(sky.streams == 7 && sky.ended == 7)
}

@Test @MainActor func inTheCircleWithNoKnownSpeedIsInTheAreaAndNotAtTheFirehouse() async {
    let (phone, sky) = (Phone(), Sky())
    let watch = watch(phone, sky)
    await watch.start([house, area], home: nil)
    sky.fixes = [Presence.Fix(latitude: 10, longitude: 20, accuracy: 60, speed: nil)]
    var told: [Presence.Report] = []
    _ = await watch.seek { told.append(watch.report()!) }
    #expect(told.map(\.inside) == [true] && told.first?.at == nil)
}

@Test @MainActor func aStillPhoneSurelyInTheCircleIsFoundAtTheFirehouseAndTheSearchEnds() async {
    let (phone, sky) = (Phone(), Sky())
    let watch = watch(phone, sky)
    await watch.start([house, area], home: nil)
    sky.fixes = [Presence.Fix(latitude: 10, longitude: 20, accuracy: 100, speed: 0)]
    var told = 0
    let gaveUp = await watch.seek { told += 1 }
    #expect(watch.report()?.at == "example-1" && told == 1 && !gaveUp && sky.seconds <= 2)
}

@Test @MainActor func aSearchThatFindsNothingEndsAfterAMinute() async {
    let (phone, sky) = (Phone(), Sky())
    let watch = watch(phone, sky)
    await watch.start([house, area], home: nil)
    var told = 0
    #expect(await watch.seek { told += 1 })
    #expect(told == 0 && sky.seconds == 60)
}

@Test @MainActor func theSearchHearsWhatIOSComesToKnowMeanwhile() async {
    let (phone, sky) = (Phone(), Sky())
    let watch = watch(phone, sky)
    await watch.start([house, area], home: nil)
    sky.each = { second in if second == 8 { phone.records = [house.key: true, area.key: true] } }
    var told = 0
    let gaveUp = await watch.seek { told += 1 }
    #expect(!gaveUp && told == 1 && sky.seconds < 15 && watch.report()?.at == "example-1")
}

@Test @MainActor func theSearchStopsWhenTheAppLeavesTheScreenOrItIsTurnedOff() async {
    for off in [false, true] {
        let (phone, sky) = (Phone(), Sky())
        let watch = watch(phone, sky)
        await watch.start([house, area], home: nil)
        sky.each = { second in
            guard second == 3 else { return }
            if off { await watch.stop() } else { sky.isOnScreen = false }
        }
        var told = 0
        let gaveUp = await watch.seek { told += 1 }
        await settle()
        #expect(!gaveUp && told == 0 && sky.seconds == 3 && sky.ended == 1)
    }
}

/// At the firehouse by iOS's word, with no fix left over from getting there.
@MainActor private func atHouse(_ phone: Phone, _ sky: Sky) async -> RegionWatch {
    let watch = watch(phone, sky)
    await watch.start([house, area], home: nil)
    await settle()
    phone.says(house, inside: true)
    phone.says(area, inside: true)
    await settle()
    #expect(watch.report()?.at == "example-1")
    return watch
}

@Test @MainActor func iOSSayingOutsideOfAPhoneThatALookFindsSurelyInsideIsNotSaidAsLeft() async {
    let (phone, sky) = (Phone(), Sky())
    let watch = await atHouse(phone, sky)
    sky.fixes = [Presence.Fix(latitude: 10, longitude: 20, accuracy: 30, speed: nil)]
    phone.says(house, inside: false)
    await until { !phone.assumed.isEmpty }
    #expect(watch.report()?.at == "example-1")
    #expect(phone.assumed == [house.key])
    // (and again: still not left, and iOS is not told round and round)
    phone.says(house, inside: false)
    await settle()
    #expect(watch.report()?.at == "example-1" && phone.assumed == [house.key])
}

/// A look that finds nothing, one too poor to be sure, and one that finds the phone outside: each is said as left.
@Test(arguments: [nil, Presence.Fix(latitude: 10.00045, longitude: 20, accuracy: 148, speed: 0),
                  Presence.Fix(latitude: 10.0011, longitude: 20, accuracy: 40, speed: 0),
                  Presence.Fix(latitude: 10.01, longitude: 20, accuracy: 10, speed: 12),
                  // (inside, but found before iOS said outside)
                  Presence.Fix(latitude: 10, longitude: 20, accuracy: 10, speed: 0, age: 30)] as [Presence.Fix?])
@MainActor private func outsideWithNoSureLookIsSaidAsLeft(_ fix: Presence.Fix?) async {
    let (phone, sky) = (Phone(), Sky())
    let watch = await atHouse(phone, sky)
    sky.fixes = fix.map { [$0] } ?? []
    phone.says(house, inside: false)
    await until { watch.report()?.at == "" }
    #expect(watch.report()?.at == "")
    #expect(phone.assumed.isEmpty)
}

@Test @MainActor func aLeavingIOSNeverToldOfIsFoundByTheLookOfAWake() async {
    let (phone, sky) = (Phone(), Sky())
    let watch = await atHouse(phone, sky)
    sky.fixes = [Presence.Fix(latitude: 10.01, longitude: 20, accuracy: 20, speed: 0)]
    await watch.recheck()
    #expect(watch.report()?.at == "")
    #expect((watch.report()?.ageSeconds ?? 99) < 5)
}

// The crossing of the look before "left" with the list of recent checks.

/// At the firehouse, the hub having taken it, with what wakes the app noted and what is sent counted.
@MainActor private func sentAtHouse(_ phone: Phone, _ sky: Sky) async -> (RegionWatch, CheckLog) {
    let watch = watch(phone, sky)
    let log = CheckLog(file: FileManager.default.temporaryDirectory.appending(path: "checks-\(UUID()).json"))
    watch.checks = log
    watch.news = { [weak watch] in
        guard let report = watch?.report() else { return }
        sky.news += 1
        log.sent(report)
    }
    await watch.start([house, area], home: nil)
    await settle()
    phone.says(house, inside: true)
    phone.says(area, inside: true)
    await settle()
    #expect(watch.report()?.at == "example-1" && log.items.first?.isSent == true)
    // (iOS's words are dated: newer is by more than a second)
    try? await Task.sleep(for: .milliseconds(1500))
    return (watch, log)
}

private let lying = Presence.Fix(latitude: 10, longitude: 20, accuracy: 30, speed: nil)
private let gone = Presence.Fix(latitude: 10.01, longitude: 20, accuracy: 20, speed: 0)

@Test @MainActor func aFalseOutsideOfAPhoneLyingIndoorsKeepsItOnWithOneRowAndNothingSent() async {
    let (phone, sky) = (Phone(), Sky())
    let (watch, log) = await sentAtHouse(phone, sky)
    let (rows, sent) = (log.items.count, sky.news)
    sky.fixes = [lying]
    let date = Date.now
    (phone.records[house.key], phone.dates[house.key]) = (false, date)
    phone.says(house, inside: false, at: date)
    await until { !phone.assumed.isEmpty }
    await settle()
    // (the next wake reads the same record again: it does not come back)
    phone.records[house.key] = false
    await watch.resume()
    #expect(watch.report()?.at == "example-1" && sky.news == sent)
    #expect(log.items.count == rows + 1)
    #expect(log.items.first.map { log.isNoChange($0) && $0.cause == .circle } == true)
    #expect(sky.streams == 1)
}

@Test @MainActor func anOutsideOnlyOnRecordTakesTheLookTooAndDoesNotComeBack() async {
    let (phone, sky) = (Phone(), Sky())
    let (watch, log) = await sentAtHouse(phone, sky)
    // (the arrival's row is moments old: a record so soon after would be counted as part of it)
    log.clear()
    let (rows, sent) = (log.items.count, sky.news)
    sky.fixes = [lying]
    (phone.records[house.key], phone.dates[house.key]) = (false, .now)
    await watch.resume()
    await watch.resume()
    #expect(watch.report()?.at == "example-1" && sky.news == sent && sky.streams == 1)
    #expect(log.items.count == rows + 1 && log.items.first?.cause == .record)
    // (and its event, come late, is that same row)
    phone.says(house, inside: false, at: phone.dates[house.key]!)
    await settle()
    #expect(log.items.count == rows + 1 && log.items.first?.cause == .circle && sky.streams == 1)
}

@Test @MainActor func aTrueLeavingWithNoFixIsSentWithOneRow() async {
    let (phone, sky) = (Phone(), Sky())
    let (watch, log) = await sentAtHouse(phone, sky)
    let (rows, sent) = (log.items.count, sky.news)
    phone.says(house, inside: false)
    await until { sky.news > sent }
    await settle()
    #expect(watch.report()?.at == "" && sky.news == sent + 1 && sky.streams == 1)
    #expect(log.items.count == rows + 1 && log.items.first?.isSent == true)
}

@Test(arguments: [false, true])
@MainActor private func aMissedLeavingIsFoundByAMovedWake(onRecord: Bool) async {
    let (phone, sky) = (Phone(), Sky())
    let (watch, log) = await sentAtHouse(phone, sky)
    let sent = sky.news
    if onRecord { (phone.records[house.key], phone.dates[house.key]) = (false, .now) }
    // (the position that came with the wake is its one look)
    await watch.moved(gone)
    #expect(watch.report()?.at == "" && sky.news == sent + 1 && sky.streams == 0)
    #expect(log.items.first?.cause == .moved && log.items.first?.isSent == true)
}

/// iOS's circles, one of whose calls never comes back.
@MainActor private final class Stuck: Circles {
    enum Call: CaseIterable { case open, keys, holds, add, remove, said, words }
    let call: Call
    var held: [String: Presence.Region] = [:]
    init(_ call: Call) { self.call = call }
    func hang(_ here: Call) async { if here == call { try? await Task.sleep(for: .seconds(600)) } }
    func keys() async -> [String]? { await hang(.keys); return held.keys.sorted() }
    func holds(_ region: Presence.Region) async -> Bool { await hang(.holds); return held[region.key] == region }
    func add(_ region: Presence.Region, inside: Bool) async { await hang(.add); held[region.key] = region }
    func remove(_ key: String) async { await hang(.remove); held[key] = nil }
    func said(_ key: String) async -> CircleWord? { await hang(.said); return nil }
    func words() async -> AsyncStream<CircleWord> { await hang(.words); return AsyncStream { _ in } }
}

@Test(arguments: Stuck.Call.allCases) @MainActor private func aCallToIOSThatNeverComesBackHoldsNothingUp(_ call: Stuck.Call) async {
    let phone = Stuck(call)
    let watch = RegionWatch(file: FileManager.default.temporaryDirectory.appending(path: "watch-\(UUID()).json"),
                            open: { await phone.hang(.open); return phone },
                            fixes: { AsyncStream { $0.yield(Presence.Fix(latitude: 10, longitude: 20, accuracy: 20)); $0.finish() } },
                            limit: .milliseconds(20))
    watch.isOnScreen = { true }
    let began = ContinuousClock.now
    // Off and on twice, each time with a look: the phone still gets to a report.
    for _ in 0..<2 {
        await watch.start([house, area], home: nil)
        await watch.check()
        #expect(watch.report()?.inside == true)
        await watch.stop()
        #expect(watch.report() == nil)
    }
    #expect(began.duration(to: .now) < .seconds(60))
}

@Test @MainActor func aCircleAddedLongAfterItWasAskedForIsTakenOffAgainAfterOff() async {
    var release: CheckedContinuation<Void, Never>?
    @MainActor final class Slow: Circles {
        var held: Set<String> = []
        var wait: (() async -> Void)?
        func keys() -> [String]? { held.sorted() }
        func holds(_ region: Presence.Region) -> Bool { held.contains(region.key) }
        func add(_ region: Presence.Region, inside: Bool) async {
            if let wait { self.wait = nil; await wait() }
            held.insert(region.key)
        }
        func remove(_ key: String) { held.remove(key) }
        func said(_ key: String) -> CircleWord? { nil }
        func words() -> AsyncStream<CircleWord> { AsyncStream { _ in } }
    }
    let phone = Slow()
    phone.wait = { await withCheckedContinuation { release = $0 } }
    let watch = RegionWatch(file: FileManager.default.temporaryDirectory.appending(path: "watch-\(UUID()).json"),
                            open: { phone }, fixes: { AsyncStream { $0.finish() } }, limit: .milliseconds(20))
    await watch.start([house], home: nil)
    await watch.stop()
    #expect(phone.held.isEmpty)
    release?.resume()
    for _ in 0..<100 where !phone.held.isEmpty || release != nil {
        try? await Task.sleep(for: .milliseconds(20))
        if phone.held.isEmpty { break }
    }
    try? await Task.sleep(for: .milliseconds(200))
    #expect(phone.held.isEmpty)
}

@Test @MainActor func offAndOnAtAFirehouseWithNoSpeedItIsInTheAreaAtOnce() async {
    let (phone, sky) = (Phone(), Sky())
    let watch = watch(phone, sky)
    sky.fixes = [Presence.Fix(latitude: 10, longitude: 20, accuracy: 10, speed: nil)]
    for _ in 0..<2 {
        await watch.start([house, area], home: nil)
        await watch.check()
        #expect(watch.report()?.inside == true && watch.report()?.at == nil)
        await watch.stop()
    }
}

// From the review of the two minutes.

private let centre = (latitude: 10.0, longitude: 20.0)

/// Fixes given by hand: each stream asked for, and what it gets as it is made.
@MainActor private final class Hand {
    var streams: [AsyncStream<Presence.Fix>.Continuation] = []
    var onStream: (Int, AsyncStream<Presence.Fix>.Continuation) -> Void = { _, _ in }
}

@MainActor private func watch(_ phone: Phone, _ hand: Hand, file: URL = FileManager.default.temporaryDirectory.appending(path: "watch-\(UUID()).json")) -> RegionWatch {
    RegionWatch(file: file, open: { phone }, fixes: {
        let (stream, out) = AsyncStream<Presence.Fix>.makeStream()
        hand.streams.append(out)
        hand.onStream(hand.streams.count, out)
        return stream
    })
}

@MainActor private func arrived(_ phone: Phone, _ watch: RegionWatch) async {
    await watch.start([house, area], home: nil)
    await settle()
    phone.says(house, inside: true)
    phone.says(area, inside: true)
    await settle()
    #expect(watch.report()?.at == "example-1")
}

private func fix(_ latitude: Double = 10, accuracy: Double = 30, age: TimeInterval = 0, stationary: Bool = false) -> Presence.Fix {
    Presence.Fix(latitude: latitude, longitude: 20, accuracy: accuracy, speed: nil, age: age, stationary: stationary)
}

@Test @MainActor func aPhoneIOSSaysIsNotMovingAndSurelyInsideIsStillThereByAnOlderPosition() async {
    let (phone, hand) = (Phone(), Hand())
    let watch = watch(phone, hand)
    await arrived(phone, watch)
    hand.onStream = { _, out in out.yield(fix(age: 600, stationary: true)); out.finish() }
    phone.says(house, inside: false)
    await until { !phone.assumed.isEmpty || watch.report()?.at == "" }
    #expect(watch.report()?.at == "example-1" && phone.assumed == [house.key])
}

@Test @MainActor func aPhoneNotMovingOutsideIsLeftAndAnOldPositionDoesNothingElse() async {
    let (phone, hand) = (Phone(), Hand())
    let watch = watch(phone, hand)
    await arrived(phone, watch)
    hand.onStream = { _, out in out.yield(fix(11, age: 600, stationary: true)); out.finish() }
    // (a look of a wake takes nothing from a position that old)
    await watch.recheck()
    #expect(watch.report()?.at == "example-1")
    phone.says(house, inside: false)
    await until { watch.report()?.at == "" }
    #expect(watch.report()?.at == "" && phone.assumed.isEmpty)
}

@Test @MainActor func anInsideNotYetToldAgainIsToldAtTheNextWake() async {
    let (phone, hand) = (Phone(), Hand())
    let watch = watch(phone, hand)
    await arrived(phone, watch)
    hand.onStream = { _, out in out.yield(fix()); out.finish() }
    phone.says(house, inside: false)
    await until { phone.assumed.count == 1 }
    // (another crossing: not the same second)
    phone.says(house, inside: false, at: .now.addingTimeInterval(2))
    // (the second look, and what follows it)
    await until { hand.streams.count == 2 }
    try? await Task.sleep(for: .milliseconds(300))
    #expect(phone.assumed.count == 1)
    watch.tellAgain = 0
    await watch.resume()
    #expect(phone.assumed.count == 2)
    await watch.resume()
    #expect(phone.assumed.count == 2)
}

@Test @MainActor func anInsideStillOwedIsToldAfterTheAppWasEnded() async {
    let (phone, hand) = (Phone(), Hand())
    let file = FileManager.default.temporaryDirectory.appending(path: "watch-\(UUID()).json")
    let first = watch(phone, hand, file: file)
    await arrived(phone, first)
    hand.onStream = { _, out in out.yield(fix()); out.finish() }
    phone.says(house, inside: false)
    await until { phone.assumed.count == 1 }
    // (another crossing: not the same second)
    phone.says(house, inside: false, at: .now.addingTimeInterval(2))
    // (the second look, and what follows it)
    await until { hand.streams.count == 2 }
    try? await Task.sleep(for: .milliseconds(300))
    let second = watch(phone, hand, file: file)
    await second.resume()
    #expect(phone.assumed.count == 2 && second.report()?.at == "example-1")
}

@Test @MainActor func aLookUnderWayBeforeTheOutsideIsNotItsAnswer() async {
    let (phone, hand) = (Phone(), Hand())
    let watch = watch(phone, hand)
    await arrived(phone, watch)
    hand.onStream = { count, out in if count > 1 { out.yield(fix()); out.finish() } }
    let check = Task { await watch.recheck() }
    await until { hand.streams.count == 1 }
    try? await Task.sleep(for: .milliseconds(50))
    phone.says(house, inside: false)
    await settle()
    hand.streams[0].yield(fix(age: 30))
    hand.streams[0].finish()
    await check.value
    await until { !phone.assumed.isEmpty || watch.report()?.at == "" }
    #expect(watch.report()?.at == "example-1" && hand.streams.count == 2)
}

@Test @MainActor func theTimeALookWaitedIsPartOfTheFixesAge() async {
    let (phone, hand) = (Phone(), Hand())
    let watch = watch(phone, hand)
    await arrived(phone, watch)
    // (good enough to settle, not so good that the look ends at once)
    hand.onStream = { _, out in
        out.yield(fix(accuracy: 60))
        Task {
            try? await Task.sleep(for: .milliseconds(1200))
            out.finish()
        }
    }
    phone.says(house, inside: false)
    await until { !phone.assumed.isEmpty }
    #expect((watch.report()?.ageSeconds ?? 0) >= 1)
}

@Test @MainActor func anEventHeardIsNotAnsweredByAnEarlierLook() async {
    let (phone, hand) = (Phone(), Hand())
    let watch = watch(phone, hand)
    await arrived(phone, watch)
    let before = Date.now
    hand.onStream = { _, out in out.finish() }
    await watch.recheck()
    hand.onStream = { _, out in out.yield(fix()); out.finish() }
    phone.says(house, inside: false, at: before)
    await until { !phone.assumed.isEmpty || watch.report()?.at == "" }
    #expect(watch.report()?.at == "example-1")
}

@Test @MainActor func theLookAndTheSendOfAnEventAreOnePieceOfBackgroundTime() async {
    let (phone, hand) = (Phone(), Hand())
    let watch = watch(phone, hand)
    await arrived(phone, watch)
    var isAwake = false, looked: [Bool] = [], sent: [Bool] = []
    watch.awake = { work in
        isAwake = true
        await work()
        isAwake = false
    }
    watch.news = { sent.append(isAwake) }
    hand.onStream = { _, out in looked.append(isAwake); out.finish() }
    phone.says(house, inside: false)
    await until { !sent.isEmpty }
    #expect(looked == [true] && sent == [true])
}
