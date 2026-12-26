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

/// The person's yes to duty by itself, and what is sent because of it. Nothing is watched or sent without that yes.
@Observable @MainActor
public final class AreaSession {
    /// Kept on the phone. No place is in it: only the yes, the count, and which answer is on its way.
    public struct Kept: Codable, Equatable, Sendable {
        public var isOn = false
        var seq = 0
        /// Turned off, and the hub doesn't have it yet.
        var offTap: Tap?
        /// The finding being sent: said again with the same count.
        var trying: Finding?

        public init() {}
    }
    struct Finding: Codable, Equatable, Sendable {
        let inside: Bool
        let at: String?
    }

    public enum Trouble: Equatable, Sendable {
        case notTurnedOn(HubFailure)
        /// The hub says this phone no longer reports: turned off, or another of the person's phones does.
        case stoppedElsewhere
    }

    public private(set) var kept: Kept
    /// The hub does this: it lists circles to watch.
    public private(set) var isOffered = false
    public private(set) var trouble: Trouble?
    public private(set) var isBusy = false

    public var isOn: Bool { kept.isOn }
    public var isOffUnsent: Bool { kept.offTap != nil }

    @ObservationIgnored private var regions: [Presence.Region] = []
    @ObservationIgnored private let hub: (any AreaHub)?
    @ObservationIgnored private weak var watch: (any RegionWatching)?
    @ObservationIgnored private let save: (Kept) -> Void
    @ObservationIgnored private var isSending = false
    @ObservationIgnored private var hasNews = false

    public init(hub: (any AreaHub)?, watch: any RegionWatching, kept: Kept = Kept(), save: @escaping (Kept) -> Void) {
        (self.hub, self.watch, self.kept, self.save) = (hub, watch, kept, save)
    }

    private func keep(_ change: (inout Kept) -> Void) {
        change(&kept)
        save(kept)
    }

    /// At every launch, also one iOS made for a circle.
    public func resume() async {
        if kept.isOn { await watch?.resume() }
        await sendOff()
    }

    /// With the app in front: what the hub lists, and whether it still counts on this phone.
    public func refresh() async {
        await sendOff()
        guard let hub else { return }
        let before = kept.seq
        do throws(HubFailure) {
            let area = try await hub.area()
            // (turned on or off while this was on its way: it says how things were)
            let isStale = kept.seq != before || isBusy
            regions = area.regions
            isOffered = !area.regions.isEmpty
            keep { $0.seq = max($0.seq, area.lastSeq ?? 0) }
            guard kept.isOn, !isStale else { return }
            guard area.sharing == "on", area.isThisPhone else { return await stopHere() }
            await watch?.start(area.regions, home: nil)
            // (turned off meanwhile)
            guard kept.isOn else { await watch?.stop(); return }
            await watch?.check()
            await send()
        } catch {
            if error == .notServed { isOffered = false }
        }
    }

    /// Only from the person's tap. The hub is told first: a report alone never turns sharing on.
    public func turnOn() async {
        guard let hub, isOffered, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        trouble = nil
        keep { ($0.offTap, $0.trying) = (nil, nil) }
        do throws(HubFailure) {
            guard case .taken("on", true, _) = try await share(true, age: 0, through: hub) else { trouble = .notTurnedOn(.unexpected); return }
        } catch {
            trouble = .notTurnedOn(error)
            return
        }
        keep { $0.isOn = true }
        await watch?.start(regions, home: nil)
        await watch?.check()
        await send()
    }

    /// Stops the watching at once, whether or not the hub can be told yet.
    public func turnOff() async {
        trouble = nil
        keep {
            ($0.isOn, $0.trying, $0.offTap) = (false, nil, .now)
            $0.seq += 1
        }
        await watch?.stop()
        await sendOff()
    }

    /// Signed out: the hub turns sharing off with the phone's sign-in. The count goes on.
    public func forget() async {
        (isOffered, trouble, regions) = (false, nil, [])
        keep { ($0.isOn, $0.offTap, $0.trying) = (false, nil, nil) }
        await watch?.stop()
    }

    private func share(_ on: Bool, age: TimeInterval, through hub: any AreaHub) async throws(HubFailure) -> AreaAnswer {
        if on { keep { $0.seq += 1 } }
        var answer = try await hub.shareArea(on, seq: kept.seq, age: age)
        if answer == .countUsed {
            keep { $0.seq += 1 }
            answer = try await hub.shareArea(on, seq: kept.seq, age: age)
        }
        if case .taken(_, _, let last) = answer { keep { $0.seq = max($0.seq, last ?? 0) } }
        return answer
    }

    private func sendOff() async {
        guard let hub, let tap = kept.offTap else { return }
        do throws(HubFailure) {
            _ = try await share(false, age: tap.age(at: .now), through: hub)
            keep { if $0.offTap == tap { $0.offTap = nil } }
        } catch {}
    }

    /// There is something to say. One send at a time; what comes meanwhile goes after it.
    public func send() async {
        hasNews = true
        guard !isSending, let hub else { return }
        isSending = true
        defer { isSending = false }
        var recounts = 0
        while hasNews, kept.isOn, let report = watch?.report() {
            hasNews = false
            let finding = Finding(inside: report.inside, at: report.at)
            if kept.trying != finding { keep { ($0.trying, $0.seq) = (finding, $0.seq + 1) } }
            do throws(HubFailure) {
                switch try await hub.reportArea(report, seq: kept.seq) {
                case .taken(let sharing, let isThisPhone, let last):
                    keep { ($0.trying, $0.seq) = (nil, max($0.seq, last ?? 0)) }
                    if sharing != "on" || !isThisPhone { await stopHere() }
                case .stopped: await stopHere()
                case .countUsed:
                    keep { $0.trying = nil }
                    recounts += 1
                    hasNews = recounts == 1
                case .refused: keep { $0.trying = nil }
                }
            } catch {
                // (said again with the next news, or when the app is next in front)
                return
            }
        }
    }

    private func stopHere() async {
        keep { ($0.isOn, $0.trying) = (false, nil) }
        trouble = .stoppedElsewhere
        await watch?.stop()
    }
}
