import Testing
@testable import SizeUpKit

private let one = Presence.Region(id: "example-1", kind: .firehouse, latitude: 10, longitude: 20, radius: 200)
private let two = Presence.Region(id: "example-2", kind: .firehouse, latitude: 11, longitude: 20, radius: 200)

/// iOS's circles, whose next `add` can be made to wait.
@MainActor private final class Phone: Circles {
    var held: [String: Presence.Region] = [:]
    var added: [String] = []
    var isHeld = false
    private var adding: CheckedContinuation<Void, Never>?
    var isWaiting: Bool { adding != nil }
    func release() { adding?.resume(); adding = nil }
    func keys() -> [String]? { held.keys.sorted() }
    func holds(_ region: Presence.Region) -> Bool { held[region.key] == region }
    func add(_ region: Presence.Region, inside: Bool) async {
        if isHeld {
            isHeld = false
            await withCheckedContinuation { adding = $0 }
        }
        held[region.key] = region
        added.append(region.id)
    }
    func remove(_ key: String) { held[key] = nil }
    func said(_ key: String) -> CircleWord? { nil }
    func words() -> AsyncStream<CircleWord> { AsyncStream { $0.finish() } }
}

@MainActor private final class Wanted { var regions = [one, two] }

@MainActor private func keeper(_ phone: Phone, _ wanted: Wanted) -> CircleKeeper {
    CircleKeeper(open: { phone }, wanted: { wanted.regions })
}

/// Lets what was just started get as far as it can.
@MainActor private func settle() async { for _ in 0..<50 { await Task.yield() } }

@Test @MainActor func turnedOffWhileCirclesAreBeingAddedNoneStays() async {
    let (phone, wanted) = (Phone(), Wanted())
    let keeper = keeper(phone, wanted)
    phone.isHeld = true
    let adding = Task { await keeper.match() }
    while !phone.isWaiting { await Task.yield() }
    wanted.regions = []
    keeper.clear()
    let stopping = Task { await keeper.match() }
    await settle()
    phone.release()
    await adding.value
    await stopping.value
    #expect(phone.held.isEmpty)
}

@Test @MainActor func onAgainRightAfterOffEverythingIsWatchedFromTheStart() async {
    let (phone, wanted) = (Phone(), Wanted())
    let keeper = keeper(phone, wanted)
    phone.isHeld = true
    let adding = Task { await keeper.match() }
    while !phone.isWaiting { await Task.yield() }
    wanted.regions = []
    keeper.clear()
    let stopping = Task { await keeper.match() }
    wanted.regions = [one, two]
    let again = Task { await keeper.match() }
    await settle()
    phone.release()
    for task in [adding, stopping, again] { await task.value }
    #expect(phone.keys() == [one.key, two.key])
    // (the one added before the "off" was taken off and added anew: iOS says again where the phone is)
    #expect(phone.added.filter { $0 == one.id }.count == 2)
}

@Test @MainActor func aCircleThatIsAsWantedStaysAndAMovedOneStartsOver() async {
    let (phone, wanted) = (Phone(), Wanted())
    let keeper = keeper(phone, wanted)
    await keeper.match()
    wanted.regions = [one, Presence.Region(id: "example-2", kind: .firehouse, latitude: 12, longitude: 20, radius: 200)]
    await keeper.match()
    #expect(phone.added == ["example-1", "example-2", "example-2"])
}
