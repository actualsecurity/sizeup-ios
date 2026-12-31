import Foundation
import Synchronization
import SizeUpAPI
import Testing
@testable import SizeUpKit

private let house = Presence.Region(id: "example-1", kind: .firehouse, latitude: 10, longitude: 20, radius: 200)

/// A hub that keeps what it was told.
private actor Hub: AreaHub {
    var state = AreaState(sharing: "off", isThisPhone: false, regions: [house], lastSeq: nil)
    var shared: [(sharing: AreaSharing, seq: Int)] = []
    var reports: [(at: String?, seq: Int)] = []
    var isReachable = true, isServed = true
    /// The write gets there and its answer doesn't come back.
    var isAnswerLost = false
    var answer: AreaAnswer?
    /// Turned away as busy this many more times, saying to wait 2 s.
    var busy = 0
    var failure: HubFailure?
    /// The firehouse of the person's company, and why it can't be read.
    var home: String?
    var homeFailure: HubFailure?
    /// The profile doesn't answer until `releaseProfile`.
    var isProfileHeld = false
    private var heldProfile: CheckedContinuation<Void, Never>?
    var isProfileWaiting: Bool { heldProfile != nil }
    func releaseProfile() { isProfileHeld = false; heldProfile?.resume(); heldProfile = nil }
    func homeFirehouse() async throws(HubFailure) -> String? {
        if isProfileHeld { await withCheckedContinuation { heldProfile = $0 } }
        if let homeFailure { throw homeFailure }
        return home
    }
    /// Sharing "on" doesn't answer until `release`.
    var isHeld = false
    private var held: CheckedContinuation<Void, Never>?
    var isWaiting: Bool { held != nil }
    func release() { isHeld = false; held?.resume(); held = nil }

    private func turnedAway() throws(HubFailure) {
        if let failure { throw failure }
        if busy > 0 {
            busy -= 1
            RetryNote.current?.seconds = 2
            throw .busy
        }
    }

    func set(_ change: @Sendable (isolated Hub) -> Void) { change(self) }

    var who: String? = "1"
    func person() -> String? { who }
    /// The list of who is in doesn't answer until `releaseArea`.
    var isAreaHeld = false
    private var heldArea: CheckedContinuation<Void, Never>?
    var isAreaWaiting: Bool { heldArea != nil }
    func releaseArea() { isAreaHeld = false; heldArea?.resume(); heldArea = nil }

    func area() async throws(HubFailure) -> AreaState {
        if isAreaHeld { await withCheckedContinuation { heldArea = $0 } }
        if let failure { throw failure }
        guard isServed else { throw .notServed }
        guard isReachable else { throw .unreachable }
        return state
    }

    func shareArea(_ sharing: AreaSharing, seq: Int, age: TimeInterval) async throws(HubFailure) -> AreaAnswer {
        shared.append((sharing, seq))
        if isHeld, sharing == .on { await withCheckedContinuation { held = $0 } }
        try turnedAway()
        guard isReachable else { throw .unreachable }
        guard isServed else { throw .notServed }
        if let answer { return answer }
        (state.sharing, state.isThisPhone) = (sharing.rawValue, true)
        if isAnswerLost { throw .unreachable }
        return .taken(sharing: state.sharing, isThisPhone: true, lastSeq: nil)
    }

    func reportArea(_ report: Presence.Report, seq: Int) throws(HubFailure) -> AreaAnswer {
        reports.append((report.at, seq))
        try turnedAway()
        guard isReachable else { throw .unreachable }
        guard isServed else { throw .notServed }
        return answer ?? .taken(sharing: "on", isThisPhone: true, lastSeq: seq)
    }
}

@MainActor private final class Watch: RegionWatching {
    var isWatching = false
    var found = Presence.Report(inside: true, at: "example-1", forSeconds: 0, ageSeconds: 0)
    /// Like the phone's: stopped, it forgets what it found until it looks again.
    private var isFound = true
    var sees = true
    var starts = 0, isAsking = false
    /// What the last start was told is home.
    var home: String?
    private var asked: CheckedContinuation<Void, Never>?
    var isWaiting: Bool { asked != nil }
    func answer() { isAsking = false; asked?.resume(); asked = nil }
    func answered() async { if isAsking { await withCheckedContinuation { asked = $0 } } }
    func start(_ regions: [Presence.Region], home: String?) { (isWatching, starts, self.home) = (true, starts + 1, home) }
    func resume() { isWatching = true }
    func check() { if sees { isFound = true } }
    /// Looks of a wake.
    var rechecks = 0
    func recheck() { rechecks += 1; if sees { isFound = true } }
    func stop() { (isWatching, isFound) = (false, false) }
    var isByFirehouse = false
    var tidies = 0
    func tidy() { tidies += 1 }
    func report() -> Presence.Report? { isWatching && isFound ? found : nil }
    /// A search: waits until `end`, or until something is found.
    var seeks = 0
    private var seeking: CheckedContinuation<Bool, Never>?
    var isSeeking: Bool { seeking != nil }
    private var told: (@MainActor () async -> Void)?
    func seek(found: @MainActor () async -> Void) async -> Bool {
        seeks += 1
        return await withoutActuallyEscaping(found) { found in
            told = found
            defer { told = nil }
            return await withCheckedContinuation { seeking = $0 }
        }
    }
    func find() async { sees = true; isFound = true; await told?() }
    func end(isOver: Bool) { seeking?.resume(returning: isOver); seeking = nil }
}

private final class Shelf: AreaStore {
    struct State { var kept: AreaSession.Kept?; var isLocked = false }
    let state = Mutex(State())
    func read() throws -> AreaSession.Kept? { try state.withLock { if $0.isLocked { throw CocoaError(.fileReadNoPermission) }; return $0.kept } }
    func write(_ kept: AreaSession.Kept) throws { try state.withLock { if $0.isLocked { throw CocoaError(.fileReadNoPermission) }; $0.kept = kept } }
}

/// What was slept, none of it really.
private final class Waits: Sendable {
    let all = Mutex<[Duration]>([])
    func add(_ wait: Duration) { all.withLock { $0.append(wait) } }
    var slept: [Duration] { all.withLock { $0 } }
}

@MainActor private final class Told { var notices: [AreaSession.Notice] = [] }

@MainActor private func session(_ hub: Hub, _ watch: Watch, _ shelf: Shelf = Shelf(), _ told: Told = Told(), _ waits: Waits = Waits()) async -> AreaSession {
    let session = AreaSession(hub: hub, watch: watch, store: shelf, tell: { told.notices.append($0) }, sleep: { waits.add($0) }, random: { 0.5 })
    await session.refresh()
    return session
}

@Test @MainActor func nothingIsWatchedOrSentUntilThePersonSaysYes() async {
    let (hub, watch) = (Hub(), Watch())
    let session = await session(hub, watch)
    await session.send()
    await session.resume()
    await session.location(isLacking: true, isAllowed: false)
    #expect(session.isOffered && !session.isOn && !watch.isWatching)
    #expect(await hub.shared.isEmpty)
    #expect(await hub.reports.isEmpty)
    await session.turnOn()
    #expect(session.isOn && watch.isWatching)
    #expect(await hub.shared.map(\.sharing) == [.on])
    #expect(await hub.reports.map(\.seq) == [2])
}

@Test @MainActor func aHubWithoutItOffersNothing() async {
    let (hub, watch) = (Hub(), Watch())
    await hub.set { $0.isServed = false }
    let session = await session(hub, watch)
    await session.turnOn()
    #expect(!session.isOffered && !session.isOn && !watch.isWatching)
    #expect(await hub.shared.isEmpty)
}

@Test @MainActor func aLeavingThatDidNotGetThroughIsSentAtTheNextWakeAlsoAfterARestart() async {
    let (hub, watch, shelf) = (Hub(), Watch(), Shelf())
    let session = await session(hub, watch, shelf)
    await session.turnOn()
    await hub.set { $0.isReachable = false }
    watch.found = Presence.Report(inside: false, at: "", forSeconds: 5, ageSeconds: 5)
    await session.send()
    #expect(session.isUnsent)
    await hub.set { $0.isReachable = true }
    let again = AreaSession(hub: hub, watch: watch, store: shelf)
    await again.resume()
    #expect(!again.isUnsent)
    #expect(await hub.reports.map(\.seq) == [2, 3, 3])
    #expect(await hub.reports.map(\.at) == ["example-1", "", ""])
}

@Test @MainActor func offStopsTheWatchingAtOnceAndIsSentUntilTheHubHasIt() async {
    let (hub, watch) = (Hub(), Watch())
    let session = await session(hub, watch)
    await session.turnOn()
    await hub.set { $0.isReachable = false }
    await session.turnOff()
    #expect(!session.isOn && !watch.isWatching && session.isOffUnsent)
    await hub.set { $0.isReachable = true }
    // Refused, or set aside: it is still to be said.
    await hub.set { $0.answer = .refused }
    await session.resume()
    await hub.set { $0.answer = .taken(sharing: "on", isThisPhone: true, lastSeq: 9) }
    await session.resume()
    #expect(session.isOffUnsent)
    await hub.set { $0.answer = nil }
    await session.resume()
    #expect(!session.isOffUnsent)
    #expect(await hub.shared.last.map { $0.sharing == .off && $0.seq > 9 } == true)
}

@Test @MainActor func turningOnAgainWithoutSignalLosesNoOff() async {
    let (hub, watch) = (Hub(), Watch())
    let session = await session(hub, watch)
    await session.turnOn()
    await hub.set { $0.isReachable = false }
    await session.turnOff()
    await session.turnOn()
    #expect(!session.isOn && session.isOffUnsent && session.turnOnFailed)
    await hub.set { $0.isReachable = true }
    await session.resume()
    #expect(!session.isOffUnsent)
    #expect(await hub.state.sharing == "off")
}

@Test @MainActor func aTurnOnWhoseAnswerWasLostIsTakenBack() async {
    let (hub, watch) = (Hub(), Watch())
    let session = await session(hub, watch)
    await hub.set { $0.isAnswerLost = true }
    await session.turnOn()
    #expect(!session.isOn)
    await hub.set { $0.isAnswerLost = false }
    await session.refresh()
    #expect(await hub.state.sharing == "off")
}

@Test @MainActor func itStopsAndSaysSoWhenAnotherPhoneTakesOverOrItIsTurnedOffElsewhere() async {
    for elsewhere in [true, false] {
        let (hub, watch, shelf, told) = (Hub(), Watch(), Shelf(), Told())
        let session = await session(hub, watch, shelf, told)
        await session.turnOn()
        if elsewhere {
            await hub.set { $0.answer = .stopped }
            await session.send()
        } else {
            await hub.set { $0.state.sharing = "off" }
            await session.refresh()
        }
        #expect(!session.isOn && !watch.isWatching && told.notices == [.stopped])
        #expect(AreaSession(hub: hub, watch: watch, store: shelf).wasStopped)
    }
}

@Test @MainActor func aPausesCheckGoesAtOnce() async {
    let (hub, watch, sent) = (Hub(), Watch(), Sent())
    let session = await session(hub, watch)
    let log = CheckLog(file: FileManager.default.temporaryDirectory.appending(path: "checks-\(UUID()).json"))
    log.toHub = { batch throws(HubFailure) -> CheckUpload in
        sent.batches.append(batch)
        return .stored
    }
    session.paused = { log.note($0 ? .paused : .resumed) }
    await session.turnOn()
    await session.location(isLacking: true, isAllowed: true)
    #expect(session.isPaused)
    await session.upload(log)
    #expect(sent.batches.map { $0.map(\.event) } == [["paused"]])
}

@MainActor private final class Sent { var batches: [[CheckWire]] = [] }

@Test @MainActor func checksGoWhileAnAreaReportKeepsFailing() async {
    let (hub, watch, sent) = (Hub(), Watch(), Sent())
    let session = await session(hub, watch)
    let log = CheckLog(file: FileManager.default.temporaryDirectory.appending(path: "checks-\(UUID()).json"))
    log.toHub = { batch throws(HubFailure) -> CheckUpload in
        sent.batches.append(batch)
        return .stored
    }
    await session.turnOn()
    await hub.set { $0.isReachable = false }
    watch.found = Presence.Report(inside: false, at: nil, forSeconds: nil, ageSeconds: 0)
    await session.send()
    #expect(session.isUnsent)
    log.add(.circle, found: .outOfArea)
    await session.upload(log)
    #expect(sent.batches.count == 1)
}

@Test @MainActor func withLocationNarrowedTheHubHearsPausedAndThePersonIsToldOnce() async {
    let (hub, watch, told) = (Hub(), Watch(), Told())
    let session = await session(hub, watch, Shelf(), told)
    await session.turnOn()
    await session.location(isLacking: true, isAllowed: true)
    await session.location(isLacking: true, isAllowed: true)
    await session.refresh()
    await session.send()
    #expect(session.isOn && session.isPaused && told.notices == [.location])
    #expect(await hub.shared.map(\.sharing) == [.on, .paused])
    #expect(await hub.reports.count == 1)
    await session.location(isLacking: false, isAllowed: true)
    #expect(!session.isPaused)
    #expect(await hub.shared.map(\.sharing) == [.on, .paused, .on])
    #expect(await hub.reports.count == 2)
}

@Test @MainActor func nothingIsSavedOverWhatCannotBeReadYet() async {
    let (hub, watch, shelf) = (Hub(), Watch(), Shelf())
    await session(hub, watch, shelf).turnOn()
    shelf.state.withLock { $0.isLocked = true }
    let early = AreaSession(hub: hub, watch: watch, store: shelf)
    await early.turnOff()
    await early.forget()
    shelf.state.withLock { $0.isLocked = false }
    #expect(shelf.state.withLock { $0.kept?.isOn } == true)
    await early.resume()
    #expect(early.isOn)
}

@Test @MainActor func withTheFeatureOffAgainNothingIsWatchedOrLeftWaiting() async {
    let (hub, watch) = (Hub(), Watch())
    let session = await session(hub, watch)
    await session.turnOn()
    await hub.set { $0.isReachable = false }
    await session.turnOff()
    await hub.set { $0.isReachable = true; $0.isServed = false }
    await session.resume()
    #expect(!session.isUnsent && !session.isOn && !session.isOffered && !watch.isWatching)
}

@Test @MainActor func signedOutNothingGoesOn() async {
    let (hub, watch) = (Hub(), Watch())
    let session = await session(hub, watch)
    await session.turnOn()
    await session.forget()
    #expect(!session.isOn && !watch.isWatching && !session.isUnsent)
}

@Test func whatIsKeptStaysOutOfBackups() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let file = KeptFile<AreaSession.Kept>(url)
    #expect(try file.read() == nil)
    try file.write(AreaSession.Kept())
    try file.write(AreaSession.Kept())
    #expect(try file.read() == AreaSession.Kept())
    #expect(try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
}

@Test func onlyTheAnswerIsSentNeverAPlace() async throws {
    let fake = FakeHub(200, try JSONSerialization.data(withJSONObject: fixture("AreaResult")))
    _ = try await fake.client().reportArea(Presence.Report(inside: true, at: "example-1", forSeconds: 12, ageSeconds: 1), seq: 7)
    let body = try #require(try JSONSerialization.jsonObject(with: await fake.sent) as? [String: Any])
    #expect(Set(body.keys) == ["inside", "at", "for_s", "seq", "age_s"])
}

@Test(arguments: [HubFailure.signInNeeded, .accountInactive]) @MainActor func aSignInEndedByTheHubStopsItAndSaysSoOnce(why: HubFailure) async {
    let (hub, watch, told) = (Hub(), Watch(), Told())
    let session = await session(hub, watch, Shelf(), told)
    await session.turnOn()
    await hub.set { $0.failure = why }
    await session.send()
    await session.resume()
    await session.refresh()
    await session.forget(isForced: true)
    #expect(!session.isOn && !session.isUnsent && !watch.isWatching && told.notices == [.signedOut])
}

@Test @MainActor func pausingAndResumingAreToldOnceEach() async {
    let (hub, watch) = (Hub(), Watch())
    let session = await session(hub, watch)
    var said: [Bool] = []
    session.paused = { said.append($0) }
    await session.turnOn()
    await session.location(isLacking: true, isAllowed: true)
    await session.location(isLacking: true, isAllowed: true)
    await session.location(isLacking: false, isAllowed: true)
    await session.location(isLacking: false, isAllowed: true)
    #expect(said == [true, false])
}

@Test @MainActor func pausedNothingIsWatchedAndAfterwardsNothingOldIsSaid() async {
    let (hub, watch) = (Hub(), Watch())
    let session = await session(hub, watch)
    await session.turnOn()
    await session.location(isLacking: true, isAllowed: true)
    await session.resume()
    await session.refresh()
    #expect(!watch.isWatching)
    // Watched afresh, and nothing found yet: nothing is said.
    watch.sees = false
    let starts = watch.starts
    await session.location(isLacking: false, isAllowed: true)
    #expect(watch.isWatching && watch.starts == starts + 1)
    #expect(await hub.reports.count == 1)
}

@Test @MainActor func nothingIsJudgedWhileIOSIsStillAsking() async {
    let (hub, watch, told) = (Hub(), Watch(), Told())
    let session = await session(hub, watch, Shelf(), told)
    watch.isAsking = true
    let turning = Task { await session.turnOn() }
    while !watch.isWaiting { await Task.yield() }
    // (what there is while the question is up: "While Using" at most)
    await session.location(isLacking: true, isAllowed: true)
    #expect(!session.isPaused && told.notices.isEmpty)
    #expect(await hub.shared.map(\.sharing) == [.on])
    #expect(await hub.reports.isEmpty)
    watch.answer()
    await turning.value
    #expect(session.isOn && !session.isPaused)
}

@Test(arguments: [false, true]) @MainActor func offOrASignOutWhileOnIsOnItsWayLeavesItOff(isSignOut: Bool) async {
    let (hub, watch) = (Hub(), Watch())
    let session = await session(hub, watch)
    await hub.set { $0.isHeld = true }
    let turning = Task { await session.turnOn() }
    while await !hub.isWaiting { await Task.yield() }
    if isSignOut { await session.forget() } else { await session.turnOff() }
    await hub.release()
    await turning.value
    #expect(!session.isOn && !watch.isWatching && !session.isUnsent)
    if !isSignOut { #expect(await hub.shared.last?.sharing == .off) }
}

@Test @MainActor func offTappedWhileAPauseIsBeingUndoneStands() async {
    let (hub, watch) = (Hub(), Watch())
    let session = await session(hub, watch)
    await session.turnOn()
    await session.location(isLacking: true, isAllowed: true)
    await hub.set { $0.isHeld = true }
    let back = Task { await session.location(isLacking: false, isAllowed: true) }
    while await !hub.isWaiting { await Task.yield() }
    await hub.set { $0.isReachable = false }
    await session.turnOff()
    await hub.set { $0.isReachable = true }
    await hub.release()
    await back.value
    #expect(!session.isOn && !watch.isWatching && session.isOffUnsent && session.mayBeWaiting)
}

@Test @MainActor func aFeatureTurnedOffAtTheHubIsSaid() async {
    let (hub, watch, told) = (Hub(), Watch(), Told())
    let session = await session(hub, watch, Shelf(), told)
    await session.turnOn()
    await hub.set { $0.isServed = false }
    await session.refresh()
    #expect(!session.isOn && told.notices == [.unserved])
}

@Test @MainActor func turnedAwayTwiceAsBusyItIsSentWithinTheSameWake() async {
    let (hub, watch, waits) = (Hub(), Watch(), Waits())
    let session = await session(hub, watch, Shelf(), Told(), waits)
    await session.turnOn()
    await hub.set { $0.busy = 2 }
    watch.found = Presence.Report(inside: false, at: "", forSeconds: 0, ageSeconds: 0)
    await session.send()
    #expect(!session.isUnsent)
    #expect(waits.slept == [.seconds(3), .seconds(3)])
    #expect(await hub.reports.map(\.seq) == [2, 3, 3, 3])
    // The same for "off".
    await hub.set { $0.busy = 2 }
    await session.turnOff()
    #expect(!session.isOffUnsent)
}

@Test @MainActor func busyOverAndOverItStaysToBeSent() async {
    let (hub, watch, waits) = (Hub(), Watch(), Waits())
    let session = await session(hub, watch, Shelf(), Told(), waits)
    await session.turnOn()
    await hub.set { $0.busy = 100 }
    watch.found = Presence.Report(inside: false, at: "", forSeconds: 0, ageSeconds: 0)
    await session.send()
    #expect(session.isUnsent && waits.slept.count == AreaSession.retries)
}

@Test @MainActor func theFirehouseOfThePersonsCompanyIsTheHomeOneAlsoWhenTheProfileCannotBeRead() async {
    let (hub, watch, shelf) = (Hub(), Watch(), Shelf())
    await hub.set { $0.home = "example-2" }
    let session = await session(hub, watch, shelf)
    await session.turnOn()
    #expect(watch.home == "example-2")
    // (kept: after a restart with no profile to read, it is still home)
    await hub.set { $0.homeFailure = .unreachable }
    let later = Watch()
    let restarted = AreaSession(hub: hub, watch: later, store: shelf)
    await restarted.refresh()
    #expect(restarted.isOn && later.home == "example-2")
    // (another company now)
    await hub.set { ($0.homeFailure, $0.home) = (nil, "example-3") }
    await restarted.refresh()
    #expect(later.home == "example-3")
    // (and none)
    await hub.set { $0.home = nil }
    await restarted.refresh()
    #expect(later.home == nil && restarted.isOn)
}

@Test @MainActor func aSignOutForgetsWhichFirehouseWasHome() async {
    let (hub, watch, shelf) = (Hub(), Watch(), Shelf())
    await hub.set { $0.home = "example-2" }
    let session = await session(hub, watch, shelf)
    await session.turnOn()
    #expect(watch.home == "example-2")
    await session.forget()
    // (whoever has the phone next, with no profile to read)
    await hub.set { $0.homeFailure = .unreachable }
    await session.refresh()
    await session.turnOn()
    #expect(session.isOn && watch.home == nil)
}

@Test @MainActor func theFirstReportDoesNotWaitForTheProfile() async {
    let (hub, watch) = (Hub(), Watch())
    let session = await session(hub, watch)
    await hub.set { ($0.isProfileHeld, $0.home) = (true, "example-2") }
    let turning = Task { await session.turnOn() }
    while await !hub.isProfileWaiting { await Task.yield() }
    #expect(await hub.reports.count == 1)
    #expect(!session.isBusy && watch.isWatching)
    await hub.releaseProfile()
    await turning.value
    #expect(session.isOn && watch.home == "example-2")
}

@Test(arguments: [false, true]) @MainActor func turnedOffByTheHubWhileTheProfileIsReadNothingIsWatched(isGone: Bool) async {
    let (hub, watch) = (Hub(), Watch())
    let session = await session(hub, watch)
    await hub.set { ($0.isProfileHeld, $0.home) = (true, "example-2") }
    let turning = Task { await session.turnOn() }
    while await !hub.isProfileWaiting { await Task.yield() }
    // (a circle's news meanwhile, and the answer ends it)
    if isGone { await hub.set { $0.isServed = false } } else { await hub.set { $0.answer = .stopped } }
    await session.send()
    #expect(!session.isOn && !watch.isWatching)
    let starts = watch.starts
    await hub.releaseProfile()
    await turning.value
    #expect(!session.isOn && !watch.isWatching && watch.starts == starts)
}

@Test func signingOutLeavesTheWordThatItTurnedThisOff() {
    #expect(Crew.Phone.goingAtSignOut(["alert", AreaSession.notice, Crew.Phone.notice]) == ["alert"])
}

// MARK: asking once, saying it again on a wake, and who is listed

private final class Hours: Sendable {
    let passed = Mutex(0.0)
    var now: Tap { let s = passed.withLock { $0 }; return Tap(boot: "a", clock: 1000 + s, wall: Date(timeIntervalSince1970: 1_700_000_000 + s)) }
    func pass(_ seconds: Double) { passed.withLock { $0 += seconds } }
}

@Test @MainActor func itIsAskedOnlyOfAPersonWhoNeverSwitchedItAndNeverAgainAfterNotNow() async {
    let (hub, watch, shelf) = (Hub(), Watch(), Shelf())
    let session = AreaSession(hub: hub, watch: watch, store: shelf)
    #expect(!session.isAskable)                                       // (nothing read yet)
    await session.refresh()
    #expect(session.isAskable)
    // (switched before, on any phone)
    await hub.set { $0.state.wasSwitched = true }
    await session.refresh()
    #expect(!session.isAskable)
    // (on, on another phone: asking would take it over)
    await hub.set { ($0.state.wasSwitched, $0.state.sharing) = (false, "on") }
    await session.refresh()
    #expect(!session.isAskable)
    await hub.set { $0.state.sharing = "off" }
    await session.refresh()
    session.decline()
    #expect(!session.isAskable && !session.isOn)
    // (not after a sign-out and a restart either)
    await session.forget()
    let restarted = AreaSession(hub: hub, watch: Watch(), store: shelf)
    await restarted.refresh()
    #expect(!restarted.isAskable)
    #expect(await hub.shared.isEmpty)
    #expect(await hub.reports.isEmpty)
}

@Test @MainActor func itIsNotAskedWhereThereIsNoAutomaticDutyNorAfterItWasTurnedOff() async {
    let area = Presence.Region(id: "area", kind: .area, latitude: 10, longitude: 20, radius: 3000)
    let (hub, watch, shelf) = (Hub(), Watch(), Shelf())
    await hub.set { $0.state.regions = [area] }
    let session = AreaSession(hub: hub, watch: watch, store: shelf)
    await session.refresh()
    #expect(session.isOffered && !session.isAskable)
    await hub.set { $0.state.regions = [house] }
    await session.refresh()
    await session.turnOn()
    #expect(session.isOn && !session.isAskable)
    await session.turnOff()
    await session.refresh()
    #expect(!session.isAskable)
}

@Test @MainActor func aWakeSaysItAgainAtMostOnceAnHourAndOnlyFromAFreshLook() async {
    let (hub, watch, shelf, hours) = (Hub(), Watch(), Shelf(), Hours())
    let session = AreaSession(hub: hub, watch: watch, store: shelf)
    session.clock = { hours.now }
    // (never without the yes)
    await session.refresh()
    await session.confirm()
    #expect(await hub.reports.isEmpty)
    await session.turnOn()
    #expect(await hub.reports.count == 1)
    hours.pass(3599)
    await session.confirm()
    #expect(await hub.reports.count == 1)
    hours.pass(1)
    await session.confirm()
    #expect(await hub.reports.count == 2)
    // (what was found long ago is not said as new)
    hours.pass(7200)
    watch.found = Presence.Report(inside: true, at: "example-1", forSeconds: 9000, ageSeconds: 7200)
    await session.confirm()
    #expect(await hub.reports.count == 2)
    // (and the phone doesn't look again at once)
    watch.found = Presence.Report(inside: true, at: "example-1", forSeconds: 9000, ageSeconds: 0)
    await session.confirm()
    #expect(await hub.reports.count == 2)
    hours.pass(600)
    await session.confirm()
    #expect(await hub.reports.count == 3)
    await session.turnOff()
    hours.pass(7200)
    await session.confirm()
    #expect(await hub.reports.count == 3)
}

@Test @MainActor func whoIsInTheAreaLeavesOutThoseOnDutyAndARowThatRanOut() async {
    let hub = Hub(), now = Date(timeIntervalSince1970: 1_700_000_000)
    let people = [AreaState.Person(member: member("1", "Casey Example"), expires: nil),
                  AreaState.Person(member: member("2", "Robin Example"), expires: now.addingTimeInterval(60)),
                  AreaState.Person(member: member("3", "Alex Example"), expires: nil)]
    await hub.set { $0.state.people = people }
    let near = InArea(hub: hub)
    #expect(near.members(except: [], at: now) == nil)
    await near.read()
    #expect(near.members(except: ["3"], at: now)?.map(\.id) == ["1", "2"])
    #expect(near.members(except: ["3"], at: now.addingTimeInterval(61))?.map(\.id) == ["1"])
    #expect(near.members(except: ["1", "2", "3"], at: now) == [])
    // (no signal: what was read stays, and says since when)
    await hub.set { $0.isReachable = false }
    await near.read()
    #expect(near.oldSince != nil && near.members(except: [], at: now)?.count == 3)
    // (not offered, or signed out: nothing at all)
    await hub.set { ($0.isReachable, $0.isServed) = (true, false) }
    await near.read()
    #expect(near.members(except: [], at: now) == nil && near.oldSince == nil)
    await hub.set { $0.isServed = true }
    await near.read()
    near.forget()
    #expect(near.members(except: [], at: now) == nil)
}

private func member(_ id: String, _ name: String) -> Member {
    Member(try! JSONDecoder().decode(Components.Schemas.Person.self, from: Data(#"{"id":"\#(id)","name":"\#(name)","callsign":""}"#.utf8)))
}

@Test @MainActor func aWakeLooksAsAWakeDoes() async {
    let (hub, watch, hours) = (Hub(), Watch(), Hours())
    let session = await session(hub, watch)
    session.clock = { hours.now }
    await session.turnOn()
    #expect(watch.rechecks == 0)
    hours.pass(3600)
    await session.confirm()
    #expect(watch.rechecks == 1)
}

@Test @MainActor func aNoIsThePersonsOwnNotThePhones() async {
    let (hub, shelf) = (Hub(), Shelf())
    let session = AreaSession(hub: hub, watch: Watch(), store: shelf)
    await session.refresh()
    session.decline()
    await session.forget()
    await session.refresh()
    #expect(!session.isAskable)
    await session.forget()
    await hub.set { $0.who = "2" }
    await session.refresh()
    #expect(session.isAskable)
}

@Test @MainActor func anAnswerThatArrivesAfterASignOutAsksNobody() async {
    let hub = Hub()
    let session = AreaSession(hub: hub, watch: Watch(), store: Shelf())
    await hub.set { $0.isAreaHeld = true }
    let reading = Task { await session.refresh() }
    while await !hub.isAreaWaiting { await Task.yield() }
    await session.forget()
    await hub.releaseArea()
    await reading.value
    #expect(!session.isAskable && !session.isOffered)
}

/// On, with a phone that finds nothing: indoors.
@MainActor private func turnedOnFindingNothing(_ hub: Hub, _ watch: Watch) async -> AreaSession {
    let session = await session(hub, watch)
    watch.sees = false
    watch.stop()
    await session.turnOn()
    while !watch.isSeeking { await Task.yield() }
    return session
}

@Test @MainActor func turnedOnWithNothingFoundItGoesOnLookingAndSendsWhatItFinds() async {
    let (hub, watch) = (Hub(), Watch())
    let session = await turnedOnFindingNothing(hub, watch)
    #expect(session.search == .looking && watch.seeks == 1)
    #expect(await hub.reports.isEmpty)
    // (one search at a time)
    session.startSearch()
    await watch.find()
    #expect(session.search == nil && watch.seeks == 1)
    #expect(await hub.reports.map(\.at) == ["example-1"])
    watch.end(isOver: false)
    await session.searched()
    #expect(session.search == nil)
}

@Test @MainActor func aMinuteWithNothingIsSaidAndCanBeTriedAgain() async {
    let (hub, watch) = (Hub(), Watch())
    let session = await turnedOnFindingNothing(hub, watch)
    watch.end(isOver: true)
    await session.searched()
    #expect(session.search == .failed)
    session.startSearch()
    while !watch.isSeeking { await Task.yield() }
    #expect(session.search == .looking && watch.seeks == 2)
    watch.end(isOver: false)
}

@Test @MainActor func theAppInFrontAgainLooksFurtherWhileThereIsNothingToSay() async {
    let (hub, watch) = (Hub(), Watch())
    let session = await turnedOnFindingNothing(hub, watch)
    session.stopSearch()
    watch.end(isOver: false)
    #expect(session.search == nil)
    await session.refresh()
    session.startSearch()
    while !watch.isSeeking { await Task.yield() }
    #expect(session.search == .looking && watch.seeks == 2)
    watch.end(isOver: false)
}

@Test @MainActor func nothingIsLookedForOrSentAfterOffOrASignOut() async {
    for signOut in [false, true] {
        let (hub, watch) = (Hub(), Watch())
        let session = await turnedOnFindingNothing(hub, watch)
        if signOut { await session.forget() } else { await session.turnOff() }
        #expect(session.search == nil && !watch.isWatching)
        await watch.find()
        watch.end(isOver: true)
        session.startSearch()
        #expect(session.search == nil && watch.seeks == 1)
        #expect(await hub.reports.isEmpty)
    }
}

@Test @MainActor func offAndOnSeveralTimesEndsInWhatWasTappedLast() async {
    let (hub, watch) = (Hub(), Watch())
    let session = await session(hub, watch)
    for _ in 0..<3 {
        await session.turnOn()
        await session.turnOff()
    }
    #expect(!session.isOn && !watch.isWatching)
    await session.turnOn()
    #expect(session.isOn && watch.isWatching && session.search == nil && !session.isUnsent)
    #expect(await hub.shared.map(\.sharing) == [.on, .off, .on, .off, .on, .off, .on])
    #expect(await hub.reports.count == 4)
}

/// At a firehouse with no speed: in the area is said, so no line says it is looking, and it looks on for the firehouse.
@Test @MainActor func inTheAreaWithTheFirehouseNotSettledItLooksOnAndSaysNoLine() async {
    let (hub, watch) = (Hub(), Watch())
    watch.found = Presence.Report(inside: true, at: nil, forSeconds: nil, ageSeconds: 0)
    let session = await session(hub, watch)
    await session.turnOn()
    while !watch.isSeeking { await Task.yield() }
    #expect(session.search == nil && watch.seeks == 1)
    #expect(await hub.reports.map(\.at).allSatisfy { $0 == nil })
    watch.end(isOver: true)
    await session.searched()
    #expect(session.search == nil)
}

@Test @MainActor func refreshSwitchedOffWhileItIsOnIsToldOnceAndPausesNothing() async {
    let (hub, watch, told) = (Hub(), Watch(), Told())
    let session = await session(hub, watch, Shelf(), told)
    // (not on: nothing to tell of)
    session.background(.on)
    session.background(.off)
    await session.turnOn()
    // (off already as it was turned on: the card says that)
    session.background(.off)
    #expect(told.notices.isEmpty)
    session.background(.on)
    session.background(.lowPower)
    session.background(.restricted)
    session.background(.off)
    session.background(.off)
    #expect(told.notices == [.refresh])
    #expect(session.isOn && !session.isPaused && watch.isWatching)
    session.background(.on)
    session.background(.off)
    #expect(told.notices == [.refresh, .refresh])
    // (who switched it off isn't told)
    session.background(.on)
    await session.turnOff()
    session.background(.off)
    #expect(told.notices == [.refresh, .refresh])
}
