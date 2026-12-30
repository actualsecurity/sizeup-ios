import Foundation
import Testing
@testable import SizeUpKit

// Invented places: two firehouses whose circles overlap, and one circle for the area around them.
private let house = Presence.Region(id: "example-1", kind: .firehouse, latitude: 10, longitude: 20, radius: 150)
private let other = Presence.Region(id: "example-2", kind: .firehouse, latitude: 10.0012, longitude: 20, radius: 150)
private let area = Presence.Region(id: "area", kind: .area, latitude: 10, longitude: 20, radius: 3000)
private let indoors = Presence.Fix(latitude: 10, longitude: 20, accuracy: 10, speed: nil)
private let standing = Presence.Fix(latitude: 10, longitude: 20, accuracy: 10, speed: 0)

/// iOS's circles, which can be slow to say what they hold, and whose events can end.
@MainActor private final class Phone: Circles {
    var held: [String: Presence.Region] = [:]
    var records: [String: CircleWord] = [:]
    /// Added as ones the phone is in, one name an add.
    var assumed: [String] = []
    var isSilent = false, isEnded = false
    private var pipe = AsyncStream<CircleWord>.makeStream()
    func keys() async -> [String]? {
        if isSilent { try? await Task.sleep(for: .seconds(600)) }
        return held.keys.sorted()
    }
    func holds(_ region: Presence.Region) -> Bool { held[region.key] == region }
    func add(_ region: Presence.Region, inside: Bool) {
        (held[region.key], records[region.key]) = (region, nil)
        if inside { assumed.append(region.key) }
    }
    func remove(_ key: String) { (held[key], records[key]) = (nil, nil) }
    func said(_ key: String) -> CircleWord? { records[key] }
    func words() -> AsyncStream<CircleWord> { isEnded ? AsyncStream { $0.finish() } : pipe.stream }
    func record(_ region: Presence.Region, inside: Bool, at date: Date = .now) { records[region.key] = CircleWord(key: region.key, inside: inside, date: date) }
    func says(_ region: Presence.Region, inside: Bool) { pipe.continuation.yield(CircleWord(key: region.key, inside: inside, date: .now)) }
    func end() { isEnded = true; pipe.continuation.finish() }
}

@MainActor private final class Sky {
    var fixes: [Presence.Fix] = []
    var seconds = 0, opens = 0
    var phones: [Phone] = []
}

@MainActor private func watch(_ sky: Sky, _ phones: [Phone], limit: Duration = .seconds(5)) -> RegionWatch {
    sky.phones = phones
    let watch = RegionWatch(file: FileManager.default.temporaryDirectory.appending(path: "watch-\(UUID()).json"),
                            open: {
                                sky.opens += 1
                                return sky.phones[min(sky.opens, sky.phones.count) - 1]
                            },
                            fixes: { AsyncStream { out in for fix in sky.fixes { out.yield(fix) }; out.finish() } },
                            sleep: { _ in
                                sky.seconds += 1
                                for _ in 0..<50 { await Task.yield() }
                            },
                            limit: limit)
    watch.isOnScreen = { true }
    return watch
}

@MainActor private func settle() async { for _ in 0..<300 { await Task.yield() } }
/// Until it is so, or a few seconds: a word of iOS's gets there by tasks of its own.
@MainActor private func until(_ so: () -> Bool) async { for _ in 0..<500 where !so() { try? await Task.sleep(for: .milliseconds(10)) } }

@Test @MainActor func iOSsOlderOutsideDoesNotBeatALookThatFoundThePhoneInside() async {
    let (phone, sky) = (Phone(), Sky())
    let watch = watch(sky, [phone])
    sky.fixes = [indoors]
    await watch.start([house, area], home: nil)
    let before = Date.now
    try? await Task.sleep(for: .milliseconds(20))
    await watch.check()
    phone.record(house, inside: false, at: before)
    var told: [String?] = []
    let gaveUp = await watch.seek { told.append(watch.report()?.at) }
    #expect(told == [nil] && watch.report()?.at == nil)
    #expect(gaveUp && sky.seconds == 60)
}

@Test @MainActor func atNoneDoesNotEndTheSearchWhileTheLastLookWasInAFirehousesCircle() async {
    let (phone, sky) = (Phone(), Sky())
    let watch = watch(sky, [phone])
    sky.fixes = [indoors]
    await watch.start([house, area], home: nil)
    await watch.check()
    try? await Task.sleep(for: .milliseconds(20))
    phone.record(house, inside: false)
    var told: [String?] = []
    let gaveUp = await watch.seek { told.append(watch.report()?.at) }
    #expect(gaveUp && sky.seconds == 60)
}

@Test @MainActor func anArrivalOnlyALookToldOfHasIOSToldItIsInsideSoThatItTellsOfTheLeaving() async {
    let (phone, sky) = (Phone(), Sky())
    let watch = watch(sky, [phone])
    sky.fixes = [standing]
    await watch.start([house, area], home: nil)
    await watch.check()
    #expect(watch.report()?.at == "example-1")
    #expect(phone.assumed == [house.key])
    // (once, and no later pass takes it back)
    await watch.check()
    await watch.resume()
    #expect(phone.assumed == [house.key] && phone.held[house.key] == house)
    try? await Task.sleep(for: .milliseconds(20))
    // (gone: no fix from the firehouse any more)
    sky.fixes = []
    phone.says(house, inside: false)
    await until { watch.report()?.at == "" }
    #expect(watch.report()?.at == "" && (watch.report()?.forSeconds ?? 99) < 1)
    await watch.stop()
    #expect(phone.held.isEmpty)
}

@Test @MainActor func anArrivalIOSToldOfItselfIsNotAddedAgain() async {
    let (phone, sky) = (Phone(), Sky())
    let watch = watch(sky, [phone])
    sky.fixes = [standing]
    await watch.start([house, area], home: nil)
    phone.says(house, inside: true)
    await until { watch.report() != nil }
    await watch.check()
    #expect(watch.report()?.at == "example-1" && phone.assumed.isEmpty)
}

@Test @MainActor func twoCirclesOnRecordAreToldApartByALookAsTwoEventsAre() async {
    let (phone, sky) = (Phone(), Sky())
    let watch = watch(sky, [phone])
    sky.fixes = [standing]
    await watch.start([house, other, area], home: nil)
    for region in [house, other, area] { phone.record(region, inside: true) }
    await watch.resume()
    #expect(watch.report()?.at == "example-1")
}

@Test @MainActor func circlesThatCouldNotBeTakenOffAtOffGoAtTheNextChance() async {
    let (phone, sky) = (Phone(), Sky())
    let watch = watch(sky, [phone], limit: .milliseconds(500))
    await watch.start([house, area], home: nil)
    phone.isSilent = true
    await watch.stop()
    #expect(phone.held.count == 2)
    phone.isSilent = false
    await watch.resume()
    #expect(phone.held.isEmpty)
}

@Test @MainActor func aRecordFromBeforeOffIsNotTakenAsCurrentAfterOn() async {
    let (phone, sky) = (Phone(), Sky())
    let watch = watch(sky, [phone], limit: .milliseconds(500))
    await watch.start([house, area], home: nil)
    let old = Date.now
    await watch.stop()
    try? await Task.sleep(for: .milliseconds(20))
    await watch.start([house, area], home: nil)
    phone.record(house, inside: true, at: old)
    phone.record(area, inside: true, at: old)
    await watch.resume()
    #expect(watch.report() == nil)
}

@Test @MainActor func anEndedReaderHasANewMonitorOpenedAtTheNextChance() async {
    let (first, second, sky) = (Phone(), Phone(), Sky())
    let watch = watch(sky, [first, second])
    await watch.start([house, area], home: nil)
    await settle()
    first.end()
    await settle()
    second.held = first.held
    await watch.resume()
    await settle()
    second.says(area, inside: true)
    second.says(house, inside: true)
    await until { watch.report()?.at == "example-1" }
    #expect(sky.opens == 2 && watch.report()?.at == "example-1")
}
