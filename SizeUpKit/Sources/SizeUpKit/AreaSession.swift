import Foundation
import Observation

/// Watches the hub's circles on the phone (`RegionWatch`).
@MainActor public protocol RegionWatching: AnyObject {
    func start(_ regions: [Presence.Region], home: String?) async
    func resume() async
    /// A look while the app runs anyway.
    func check() async
    func stop() async
    /// What there is to say now, its ages counted to this moment.
    func report() -> Presence.Report?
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
        /// The hub said this phone no longer reports.
        var wasStopped = false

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

    /// What the person is told of, once each time it happens, whether or not the app is on screen.
    public enum Notice: Equatable, Sendable { case location, stopped }

    public private(set) var kept = Kept()
    /// The hub does this: it lists circles to watch.
    public private(set) var isOffered = false
    public private(set) var isBusy = false
    private var failure: HubFailure?

    public var isOn: Bool { kept.isOn }
    public var isPaused: Bool { kept.isPaused }
    public var isUnsent: Bool { kept.stop != nil || kept.isReportUnsent }
    public var isOffUnsent: Bool { kept.stop?.sharing == .off }
    public var wasStopped: Bool { kept.wasStopped }
    public var turnOnFailed: Bool { failure != nil }

    @ObservationIgnored private var isLoaded = false
    @ObservationIgnored private var regions: [Presence.Region] = []
    @ObservationIgnored private let hub: (any AreaHub)?
    @ObservationIgnored private weak var watch: (any RegionWatching)?
    @ObservationIgnored private let store: any AreaStore
    @ObservationIgnored private let tell: (Notice) -> Void
    @ObservationIgnored private var isSending = false
    @ObservationIgnored private var hasNews = false

    public init(hub: (any AreaHub)?, watch: any RegionWatching, store: any AreaStore, tell: @escaping (Notice) -> Void = { _ in }) {
        (self.hub, self.watch, self.store, self.tell) = (hub, watch, store, tell)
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
        if kept.isOn { await watch?.resume() }
        await sendStop()
        if kept.isReportUnsent { await send() }
    }

    /// With the app in front: what the hub lists, and whether it still counts on this phone.
    public func refresh() async {
        guard load(), !isBusy else { return }
        await sendStop()
        guard let hub else { return }
        let before = kept.seq
        do throws(HubFailure) {
            let area = try await hub.area()
            // (turned on or off while this was on its way: it says how things were)
            let isStale = kept.seq != before || isBusy
            regions = area.regions
            isOffered = !area.regions.isEmpty
            keep { $0.seq = max($0.seq, area.lastSeq ?? 0) }
            guard !isStale else { return }
            if !kept.isOn {
                // The hub has this phone on and the app has it off (a "turn on" whose answer was lost): off.
                guard kept.stop == nil, area.sharing == "on", area.isThisPhone else { return }
                keep { ($0.seq, $0.stop) = ($0.seq + 1, Stop(sharing: .off, tap: .now)) }
                return await sendStop()
            }
            guard area.isThisPhone, area.sharing == "on" || (kept.isPaused && area.sharing == "paused") else { return await stopHere() }
            await watch?.start(area.regions, home: nil)
            // (turned off meanwhile)
            guard kept.isOn else { await watch?.stop(); return }
            guard !kept.isPaused else { return }
            await watch?.check()
            await send()
        } catch {
            if error == .notServed { await gone() }
        }
    }

    /// Only from the person's tap. The hub is told first: a report alone never turns sharing on.
    public func turnOn() async {
        guard load(), let hub, isOffered, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        failure = nil
        keep { ($0.trying, $0.isReportUnsent, $0.wasStopped) = (nil, false, false) }
        do throws(HubFailure) {
            guard case .taken("on", true, _) = try await share(.on, age: 0, through: hub) else { failure = .unexpected; return }
        } catch {
            // (an "off" still waiting goes on waiting)
            failure = error
            return
        }
        keep { ($0.isOn, $0.isPaused, $0.stop) = (true, false, nil) }
        await watch?.start(regions, home: nil)
        await watch?.check()
        await send()
    }

    /// Stops the watching at once, whether or not the hub can be told yet.
    public func turnOff() async {
        guard load() else { return }
        failure = nil
        keep {
            ($0.isOn, $0.isPaused, $0.trying, $0.isReportUnsent, $0.wasStopped) = (false, false, nil, false, false)
            ($0.seq, $0.stop) = ($0.seq + 1, Stop(sharing: .off, tap: .now))
        }
        await watch?.stop()
        await sendStop()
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
            await sendStop()
        } else if !isLacking, kept.isPaused, let hub {
            do throws(HubFailure) {
                // (not to take over from a phone turned on meanwhile)
                let area = try await hub.area()
                keep { $0.seq = max($0.seq, area.lastSeq ?? 0) }
                guard kept.isOn, kept.isPaused else { return }
                guard area.isThisPhone, area.sharing != "off" else { return await stopHere() }
                guard case .taken("on", true, _) = try await share(.on, age: 0, through: hub) else { return }
                keep { ($0.isPaused, $0.stop) = (false, nil) }
                await watch?.check()
                await send()
            } catch {}
        }
    }

    /// Signed out: the hub turns sharing off with the phone's sign-in. The count goes on.
    public func forget() async {
        guard load() else { return }
        (isOffered, failure, regions) = (false, nil, [])
        keep {
            let (seq, had) = ($0.seq, $0.hadLocation)
            $0 = Kept()
            ($0.seq, $0.hadLocation) = (seq, had)
        }
        await watch?.stop()
    }

    private func share(_ sharing: AreaSharing, age: TimeInterval, through hub: any AreaHub) async throws(HubFailure) -> AreaAnswer {
        if sharing == .on { keep { $0.seq += 1 } }
        var answer = try await hub.shareArea(sharing, seq: kept.seq, age: age)
        if answer == .countUsed {
            keep { $0.seq += 1 }
            answer = try await hub.shareArea(sharing, seq: kept.seq, age: age)
        }
        if case .taken(_, _, let last) = answer { keep { $0.seq = max($0.seq, last ?? 0) } }
        return answer
    }

    /// Kept until the hub has it, or says that a later choice from another of the person's phones stands.
    private func sendStop() async {
        guard let hub, let stop = kept.stop, !isBusy else { return }
        do throws(HubFailure) {
            guard case .taken(let sharing, let isThisPhone, _) = try await share(stop.sharing, age: stop.tap.age(at: .now), through: hub) else { return }
            guard kept.stop == stop else { return }
            if sharing == stop.sharing.rawValue || sharing == "off" || !isThisPhone {
                keep { $0.stop = nil }
            } else {
                // (the next try counts past what stood in its way)
                keep { $0.seq += 1 }
            }
        } catch {
            if error == .notServed { await gone() }
        }
    }

    /// There is something to say. One send at a time; what comes meanwhile goes after it.
    public func send() async {
        guard load() else { return }
        hasNews = true
        guard !isSending, let hub else { return }
        isSending = true
        defer { isSending = false }
        var recounts = 0
        while hasNews, kept.isOn, !kept.isPaused, let report = watch?.report() {
            hasNews = false
            let finding = Finding(inside: report.inside, at: report.at)
            if kept.trying != finding { keep { ($0.trying, $0.seq) = (finding, $0.seq + 1) } }
            do throws(HubFailure) {
                switch try await hub.reportArea(report, seq: kept.seq) {
                case .taken(let sharing, let isThisPhone, let last):
                    keep { ($0.trying, $0.isReportUnsent, $0.seq) = (nil, false, max($0.seq, last ?? 0)) }
                    if sharing != "on" || !isThisPhone { await stopHere() }
                case .stopped: await stopHere()
                case .countUsed:
                    keep { $0.trying = nil }
                    recounts += 1
                    hasNews = recounts == 1
                case .refused: keep { ($0.trying, $0.isReportUnsent) = (nil, false) }
                }
            } catch {
                if error == .notServed { return await gone() }
                // (said again at the next wake)
                if kept.isOn { keep { $0.isReportUnsent = true } }
                return
            }
        }
    }

    private func stopHere() async {
        guard kept.isOn else { return }
        keep { ($0.isOn, $0.isPaused, $0.trying, $0.isReportUnsent, $0.stop, $0.wasStopped) = (false, false, nil, false, nil, true) }
        tell(.stopped)
        await watch?.stop()
    }

    /// The hub no longer does this: nothing is watched, and nothing waits to be sent.
    private func gone() async {
        isOffered = false
        keep { ($0.isOn, $0.isPaused, $0.trying, $0.isReportUnsent, $0.stop) = (false, false, nil, false, nil) }
        await watch?.stop()
    }
}
