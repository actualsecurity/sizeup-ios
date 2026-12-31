import Foundation
import Observation

/// Watches the hub's circles on the phone (`RegionWatch`).
@MainActor public protocol RegionWatching: AnyObject {
    func start(_ regions: [Presence.Region], home: String?) async
    /// Returns once iOS has had the person's answer to what `start` made it ask; at once when it asks nothing.
    func answered() async
    func resume() async
    /// A look with the app open.
    func check() async
    /// A look while iOS has it running for something else: it arrives nowhere (`Presence.Look.woken`).
    func recheck() async
    func stop() async
    /// What there is to say now, its ages counted to this moment.
    func report() -> Presence.Report?
    /// Goes on looking while the app is on screen, for a minute at most; `found` whenever there is something more to
    /// say. True when the whole minute went by.
    func seek(found: @MainActor () async -> Void) async -> Bool
    /// The last look was inside a firehouse's circle.
    var isByFirehouse: Bool { get }
    /// With nothing to watch: takes off what an "off" couldn't.
    func tidy() async
}

/// Where the yes is kept. `read` throws while it can't be read.
public protocol AreaStore: Sendable {
    func read() throws -> AreaSession.Kept?
    func write(_ kept: AreaSession.Kept) throws
}

extension KeptFile: AreaStore where Value == AreaSession.Kept {}

/// The person's yes to duty by itself, and what is sent because of it. Nothing is watched or sent without that yes.
/// What the hub hasn't had is kept, and sent again at every wake (`resume`) and when the app is in front (`refresh`).
@Observable @MainActor
public final class AreaSession {
    public struct Kept: Codable, Equatable, Sendable {
        public var isOn = false
        /// Who said "Not now", or turned it off by hand: that person isn't asked again. Empty: it isn't known who.
        var declinedBy: String?
        /// Who is signed in, as last read.
        var person: String?
        /// When the hub last took a finding.
        var said: Tap?
        var seq = 0
        /// Off or paused, and the hub doesn't have it yet.
        var stop: Stop?
        /// The finding being sent: said again with the same count.
        var trying: Finding?
        /// The last try to send a finding didn't get through.
        var isReportUnsent = false
        /// Location was turned off or narrowed: the hub is told the sharing is paused.
        var isPaused = false
        public internal(set) var hadLocation = false
        /// Background App Refresh was last seen on with it on. (Optional: an earlier version's file has none.)
        var hadRefresh: Bool?
        /// The hub said this phone no longer reports.
        var wasStopped = false
        /// The firehouse of the person's company, as last read: it picks between two circles that both hold the phone.
        var home: String?

        public init() {}
    }
    struct Stop: Codable, Equatable, Sendable {
        let sharing: AreaSharing
        let tap: Tap
    }
    struct Finding: Codable, Equatable, Sendable {
        let inside: Bool
        let at: String?
    }

    /// The notification that says it. Signing out leaves it: it may be saying that the sign-out turned this off.
    public nonisolated static let notice = "autoduty"

    /// What the person is told of, once each time it happens, whether or not the app is on screen.
    public enum Notice: Equatable, Sendable {
        case location, stopped
        /// Background App Refresh was switched off.
        case refresh
        /// The sign-in, or the account, was ended for them.
        case signedOut
        /// The hub no longer does this.
        case unserved
    }

    /// The phone has nothing to say yet: it is looking, or a minute of looking gave nothing.
    public enum Search: Sendable { case looking, failed }

    /// Told when it pauses for want of location (true) and when it goes on (false).
    @ObservationIgnored public var paused: (Bool) -> Void = { _ in }
    public private(set) var kept = Kept()
    public private(set) var search: Search?
    @ObservationIgnored private var searching: Task<Void, Never>?
    /// The hub does this: it lists circles to watch.
    public private(set) var isOffered = false
    public private(set) var isBusy = false
    /// The hub does automatic duty and has never been switched for this person.
    private var isNew = false
    private var failure: HubFailure?

    public var isOn: Bool { kept.isOn }
    public var isPaused: Bool { kept.isPaused }
    public var isUnsent: Bool { kept.stop != nil || kept.isReportUnsent }
    public var isOffUnsent: Bool { kept.stop?.sharing == .off }
    public var wasStopped: Bool { kept.wasStopped }
    public var turnOnFailed: Bool { failure != nil }
    /// Whether to ask for it, once: it isn't on, and the person has never said either way.
    public var isAskable: Bool {
        isNew && !kept.isOn && kept.stop == nil && !kept.wasStopped
            && (kept.declinedBy.map { !$0.isEmpty && kept.person != nil && $0 != kept.person } ?? true)
    }
    /// A phone that stays put says so again when it runs anyway, this often at most.
    static let confirmEvery: TimeInterval = 3600
    /// And looks no more often than this where a look found nothing.
    static let lookEvery: TimeInterval = 600
    /// Something waits to be sent, or that can't be told yet: what a wake with a signal is for.
    public var mayBeWaiting: Bool {
        let isRead = load()
        return hub != nil && (!isRead || isUnsent)
    }

    /// The most that goes on waiting and trying again within one wake, so that the last try ends within 25 s.
    static let patience = Duration.seconds(15)
    static let retries = 3

    @ObservationIgnored private var isLoaded = false
    @ObservationIgnored private var regions: [Presence.Region] = []
    @ObservationIgnored private let hub: (any AreaHub)?
    @ObservationIgnored private weak var watch: (any RegionWatching)?
    @ObservationIgnored private let store: any AreaStore
    @ObservationIgnored private let tell: (Notice) -> Void
    @ObservationIgnored private var isSending = false
    @ObservationIgnored private var looked: Tap?
    @ObservationIgnored var clock: () -> Tap = { .now }
    @ObservationIgnored private var hasNews = false
    /// Moves with "Turn off" and a sign-out: what was under way before is dropped.
    @ObservationIgnored private var choice = 0
    @ObservationIgnored private var signOuts = 0
    @ObservationIgnored private let sleep: @Sendable (Duration) async -> Void
    @ObservationIgnored private let random: () -> Double

    public init(hub: (any AreaHub)?, watch: any RegionWatching, store: any AreaStore, tell: @escaping (Notice) -> Void = { _ in },
                sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
                random: @escaping () -> Double = { .random(in: 0..<1) }) {
        (self.hub, self.watch, self.store, self.tell, self.sleep, self.random) = (hub, watch, store, tell, sleep, random)
        load()
    }

    /// False before the first unlock: nothing is done then, and above all nothing is saved over what is there.
    @discardableResult private func load() -> Bool {
        if !isLoaded {
            do {
                kept = try store.read() ?? Kept()
                isLoaded = true
            } catch {}
        }
        return isLoaded
    }

    private func keep(_ change: (inout Kept) -> Void) {
        guard isLoaded else { return }
        change(&kept)
        try? store.write(kept)
    }

    /// At every launch and every wake, also one iOS made for a circle: what is still unsent goes.
    public func resume() async {
        guard load() else { return }
        if kept.isOn, !kept.isPaused { await watch?.resume() } else { await watch?.tidy() }
        await sendStop()
        if kept.isReportUnsent { await send() }
    }

    /// With the app in front: what the hub lists, and whether it still counts on this phone.
    public func refresh() async {
        guard load(), !isBusy else { return }
        if !kept.isOn || kept.isPaused { await watch?.tidy() }
        await sendStop()
        guard let hub else { return }
        let before = kept.seq, signedIn = signOuts
        do throws(HubFailure) {
            let area = try await hub.area()
            // (signed out while this was on its way: none of it is for whoever is next)
            guard signOuts == signedIn else { return }
            // (turned on or off while this was on its way: it says how things were)
            let isStale = kept.seq != before || isBusy
            regions = area.regions
            isOffered = !area.regions.isEmpty
            keep { $0.seq = max($0.seq, area.lastSeq ?? 0) }
            guard !isStale else { return }
            if !kept.isOn { await learnPerson(through: hub) }
            guard signOuts == signedIn, !isBusy, kept.seq == max(before, area.lastSeq ?? 0) else { return }
            isNew = area.sharing == "off" && !area.wasSwitched && area.regions.contains { $0.kind == .firehouse }
            if !kept.isOn {
                // The hub has this phone on and the app has it off (a "turn on" whose answer was lost): off.
                guard kept.stop == nil, area.sharing == "on", area.isThisPhone else { return }
                keep { ($0.seq, $0.stop) = ($0.seq + 1, Stop(sharing: .off, tap: .now)) }
                return await sendStop()
            }
            guard area.isThisPhone, area.sharing == "on" || (kept.isPaused && area.sharing == "paused") else { return await stopHere() }
            guard !kept.isPaused else { return }
            await watch?.start(area.regions, home: kept.home)
            // (turned off or paused meanwhile)
            guard kept.isOn, !kept.isPaused else { await watch?.stop(); return }
            await watch?.check()
            await send()
            await watchFromHome()
        } catch {
            await ended(by: error)
        }
        if kept.isOn { await learnPerson(through: hub) }
    }

    /// Who is signed in, asked once: a "no" is theirs and not the phone's.
    private func learnPerson(through hub: any AreaHub) async {
        guard kept.person == nil else { return }
        let signedIn = signOuts
        guard let person = try? await hub.person(), signOuts == signedIn else { return }
        keep { $0.person = person }
    }

    /// With the app in front and it on: looks further while the phone has nothing to say of a firehouse. One at a time.
    public func startSearch() {
        guard load(), kept.isOn, !kept.isPaused, !isBusy, searching == nil, let watch else { return }
        let report = watch.report()
        guard report?.at == nil || report?.at == "" && watch.isByFirehouse else { return search = nil }
        search = report == nil ? .looking : nil
        searching = Task { [weak self] in
            // (the send is not cut short with the search)
            let isOver = await watch.seek { [weak self] in await Task { await self?.send() }.value }
            guard let self, !Task.isCancelled else { return }
            self.searching = nil
            self.search = watch.report() != nil ? nil : isOver ? .failed : .looking
        }
    }

    /// The app left the screen, or there is no more looking to do.
    public func stopSearch() {
        searching?.cancel()
        (searching, search) = (nil, nil)
    }

    /// Returns when the search under way is over.
    func searched() async { await searching?.value }

    /// Only from the person's tap. The hub is told first: a report alone never turns sharing on.
    public func turnOn() async {
        guard load(), let hub, isOffered, !isBusy else { return }
        isBusy = true
        let isWatched = await begin(through: hub)
        isBusy = false
        guard isWatched else { return }
        startSearch()
        await watchFromHome()
    }

    /// The yes told to the hub, the watching begun and what there is to say sent. True when all of that was done.
    private func begin(through hub: any AreaHub) async -> Bool {
        failure = nil
        let chosen = choice
        keep { ($0.trying, $0.isReportUnsent, $0.wasStopped, $0.said, $0.hadRefresh) = (nil, false, false, nil, nil) }
        looked = nil
        do throws(HubFailure) {
            let answer = try await share(.on, age: { 0 }, through: hub) { choice == chosen }
            // ("Turn off" or a sign-out meanwhile: it stays off, and the hub is told)
            guard choice == chosen else { await sendStopAfterTurnOn(); return false }
            guard case .taken("on", true, _) = answer else { failure = .unexpected; return false }
        } catch {
            guard choice == chosen else { await sendStopAfterTurnOn(); return false }
            // (an "off" still waiting goes on waiting)
            failure = error
            await ended(by: error)
            return false
        }
        keep { ($0.isOn, $0.isPaused, $0.stop) = (true, false, nil) }
        stopSearch()
        search = .looking
        await watch?.start(regions, home: kept.home)
        // (what iOS allows isn't judged until the person has answered it: this is still busy)
        await watch?.answered()
        guard choice == chosen else { await sendStopAfterTurnOn(); return false }
        await watch?.check()
        await send()
        guard choice == chosen else { await sendStopAfterTurnOn(); return false }
        return true
    }

    /// The profile is one more thing to wait for, so it is read after what there was to say: with news of the home
    /// firehouse the watching starts again, if it is still wanted by then.
    private func watchFromHome() async {
        guard await learnHome(), kept.isOn, !kept.isPaused else { return }
        await watch?.start(regions, home: kept.home)
        guard kept.isOn, !kept.isPaused else { await watch?.stop(); return }
        await watch?.check()
        await send()
    }

    /// Reads which firehouse is the person's company's; true when that is news. One that can't be read stays as known, and
    /// ends nothing.
    private func learnHome() async -> Bool {
        guard let hub, kept.isOn else { return false }
        let chosen = choice
        do throws(HubFailure) {
            let home = try await hub.homeFirehouse()
            guard choice == chosen, kept.home != home else { return false }
            keep { $0.home = home }
            return true
        } catch {
            return false
        }
    }

    /// An "off" tapped while "on" was on its way waited for it.
    private func sendStopAfterTurnOn() async {
        isBusy = false
        if !kept.isOn { await watch?.stop() }
        await sendStop()
    }

    /// Stops the watching at once, whether or not the hub can be told yet.
    public func turnOff() async {
        guard load() else { return }
        failure = nil
        choice += 1
        stopSearch()
        keep {
            $0.declinedBy = $0.person ?? ""
            ($0.isOn, $0.isPaused, $0.trying, $0.isReportUnsent, $0.wasStopped) = (false, false, nil, false, false)
            ($0.seq, $0.stop) = ($0.seq + 1, Stop(sharing: .off, tap: .now))
        }
        await watch?.stop()
        await sendStop()
    }

    /// "Not now".
    public func decline() {
        guard load() else { return }
        keep { $0.declinedBy = $0.person ?? "" }
    }

    public var isConfirmDue: Bool {
        guard load(), kept.isOn, !kept.isPaused, !isBusy else { return false }
        let now = clock()
        return (kept.said.map { $0.age(at: now) >= Self.confirmEvery } ?? true) && (looked.map { $0.age(at: now) >= Self.lookEvery } ?? true)
    }

    /// Woken for something else: a look, and what it is sure of is said again. Nothing found before is said as new.
    public func confirm() async {
        guard isConfirmDue else { return }
        looked = clock()
        await watch?.recheck()
        guard kept.isOn, !kept.isPaused, let report = watch?.report(), report.ageSeconds < 60 else { return }
        await send()
    }

    /// What iOS says of Background App Refresh now. Said once when it goes off with this on; it pauses nothing, as it
    /// all still works with the app open.
    public func background(_ refresh: BackgroundRefresh) {
        // (a phone paused for want of location has that to be told of first)
        guard load(), kept.isOn, !kept.isPaused, !isBusy else { return }
        if refresh == .on, kept.hadRefresh != true {
            keep { $0.hadRefresh = true }
        } else if refresh == .off, kept.hadRefresh == true {
            keep { $0.hadRefresh = false }
            tell(.refresh)
        }
    }

    /// What iOS allows now. `isLacking`: too little to be told of circles while the app is closed.
    public func location(isLacking: Bool, isAllowed: Bool) async {
        guard load() else { return }
        if isAllowed, !kept.hadLocation { keep { $0.hadLocation = true } }
        guard kept.isOn, !isBusy else { return }
        if isLacking, !kept.isPaused {
            keep {
                ($0.isPaused, $0.trying, $0.isReportUnsent) = (true, nil, false)
                ($0.seq, $0.stop) = ($0.seq + 1, Stop(sharing: .paused, tap: .now))
            }
            tell(.location)
            paused(true)
            stopSearch()
            // (nothing is watched while paused, and where the phone was before it is forgotten)
            await watch?.stop()
            await sendStop()
        } else if !isLacking, kept.isPaused, let hub {
            let chosen = choice
            do throws(HubFailure) {
                // (not to take over from a phone turned on meanwhile)
                let area = try await hub.area()
                keep { $0.seq = max($0.seq, area.lastSeq ?? 0) }
                guard choice == chosen, kept.isOn, kept.isPaused else { return }
                guard area.isThisPhone, area.sharing != "off" else { return await stopHere() }
                guard case .taken("on", true, _) = try await share(.on, age: { 0 }, through: hub, isWanted: { choice == chosen }) else { return }
                // ("Turn off" tapped meanwhile keeps its waiting "off")
                guard choice == chosen, kept.isOn else { return }
                keep { ($0.isPaused, $0.stop) = (false, nil) }
                paused(false)
                regions = area.regions
                // (from nothing: only what is found from now on is said)
                await watch?.start(area.regions, home: kept.home)
                await watch?.check()
                await send()
                startSearch()
            } catch {
                await ended(by: error)
            }
        }
    }

    /// Signed out: the hub turns sharing off with the phone's sign-in. The count goes on.
    /// `isForced`: nobody asked to be signed out, so it is said.
    public func forget(isForced: Bool = false) async {
        guard load() else { return }
        let wasOn = kept.isOn
        stopSearch()
        choice += 1
        signOuts += 1
        (isOffered, isNew, looked, failure, regions) = (false, false, nil, nil, [])
        keep {
            let (seq, had, declined) = ($0.seq, $0.hadLocation, $0.declinedBy)
            $0 = Kept()
            ($0.seq, $0.hadLocation, $0.declinedBy) = (seq, had, declined)
        }
        if isForced, wasOn { tell(.signedOut) }
        await watch?.stop()
    }

    private func share(_ sharing: AreaSharing, age: () -> TimeInterval, through hub: any AreaHub,
                       isWanted: () -> Bool) async throws(HubFailure) -> AreaAnswer {
        var answer = AreaAnswer.countUsed
        if sharing == .on { keep { $0.seq += 1 } }
        for recount in [false, true] {
            if recount {
                guard answer == .countUsed, isWanted() else { break }
                keep { $0.seq += 1 }
            }
            let seq = kept.seq
            answer = try await patiently({ () throws(HubFailure) in try await hub.shareArea(sharing, seq: seq, age: age()) },
                                         isWanted: { isWanted() && kept.seq == seq })
        }
        if case .taken(_, _, let last) = answer { keep { $0.seq = max($0.seq, last ?? 0) } }
        return answer
    }

    /// A write the hub turns away as busy, saying how long to wait, is tried again within this wake: after that and a
    /// random bit, so that phones that arrived or left together don't come back together. After a few, or when what
    /// there is to say has changed, it fails as it did.
    private func patiently<T: Sendable>(_ write: () async throws(HubFailure) -> T, isWanted: () -> Bool) async throws(HubFailure) -> T {
        var spent = Duration.zero, tries = 0
        while true {
            let note = RetryNote(), began = ContinuousClock.now
            let result: Result<T, HubFailure> = await RetryNote.$current.withValue(note) {
                do throws(HubFailure) { return .success(try await write()) } catch { return .failure(error) }
            }
            spent += began.duration(to: .now)
            guard case .failure(.busy) = result, let asked = note.seconds, tries < Self.retries else { return try result.get() }
            let wait = Duration.seconds(max(asked, 0) + 2 * random())
            guard spent + wait <= Self.patience, isWanted() else { return try result.get() }
            await sleep(wait)
            guard isWanted() else { return try result.get() }
            spent += wait
            tries += 1
        }
    }

    /// Kept until the hub has it, or says that a later choice from another of the person's phones stands.
    private func sendStop() async {
        guard let hub, let stop = kept.stop, !isBusy else { return }
        do throws(HubFailure) {
            guard case .taken(let sharing, let isThisPhone, _) = try await share(stop.sharing, age: { stop.tap.age(at: .now) }, through: hub,
                                                                               isWanted: { kept.stop == stop }) else { return }
            guard kept.stop == stop else { return }
            if sharing == stop.sharing.rawValue || sharing == "off" || !isThisPhone {
                keep { $0.stop = nil }
            } else {
                // (the next try counts past what stood in its way)
                keep { $0.seq += 1 }
            }
        } catch {
            await ended(by: error)
        }
    }

    /// There is something to say. One send at a time; what comes meanwhile goes after it.
    public func send() async {
        guard load() else { return }
        if watch?.report() != nil { search = nil }
        hasNews = true
        guard !isSending, let hub else { return }
        isSending = true
        defer { isSending = false }
        var recounts = 0
        while hasNews, kept.isOn, !kept.isPaused, let report = watch?.report() {
            hasNews = false
            let finding = Finding(inside: report.inside, at: report.at)
            if kept.trying != finding { keep { ($0.trying, $0.seq) = (finding, $0.seq + 1) } }
            let seq = kept.seq
            do throws(HubFailure) {
                let answer = try await patiently({ () throws(HubFailure) in try await hub.reportArea(report, seq: seq) },
                                                 isWanted: { !hasNews && kept.isOn && !kept.isPaused && kept.seq == seq })
                switch answer {
                case .taken(let sharing, let isThisPhone, let last):
                    keep { ($0.trying, $0.isReportUnsent, $0.seq, $0.said) = (nil, false, max($0.seq, last ?? 0), clock()) }
                    if sharing != "on" || !isThisPhone { await stopHere() }
                case .stopped: await stopHere()
                case .countUsed:
                    keep { $0.trying = nil }
                    recounts += 1
                    hasNews = recounts == 1
                case .refused: keep { ($0.trying, $0.isReportUnsent) = (nil, false) }
                }
            } catch {
                if await ended(by: error) { return }
                // (there is newer to say: that instead)
                if error == .busy, hasNews { continue }
                // (said again at the next wake)
                if kept.isOn { keep { $0.isReportUnsent = true } }
                return
            }
        }
    }

    private func stopHere() async {
        guard kept.isOn else { return }
        stopSearch()
        keep { ($0.isOn, $0.isPaused, $0.trying, $0.isReportUnsent, $0.stop, $0.wasStopped) = (false, false, nil, false, nil, true) }
        tell(.stopped)
        await watch?.stop()
    }

    /// What ends it for good, rather than for now. True when `error` was one of those.
    @discardableResult private func ended(by error: HubFailure) async -> Bool {
        switch error {
        case .notServed: await gone()
        case .signInNeeded, .accountInactive: await forget(isForced: true)
        default: return false
        }
        return true
    }

    /// The hub no longer does this: nothing is watched, and nothing waits to be sent.
    private func gone() async {
        (isOffered, isNew) = (false, false)
        stopSearch()
        if kept.isOn { tell(.unserved) }
        keep { ($0.isOn, $0.isPaused, $0.trying, $0.isReportUnsent, $0.stop) = (false, false, nil, false, nil) }
        await watch?.stop()
    }
}
