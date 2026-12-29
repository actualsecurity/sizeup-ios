#if os(iOS)
import CoreLocation
import Foundation

/// The CoreLocation side of `Presence`: asks iOS to watch the hub's circles and says when there is something to send.
/// No logic of its own.
///
/// Call `start` or `resume` as soon as the app launches, also when iOS launched it for a region: the events wait for a
/// monitor of the same name. It needs "Always" and precise location, and both usage strings in Info.plist.
@MainActor
public final class RegionWatch: RegionWatching {
    private let file: KeptFile<Presence>
    private var isLoaded = false
    /// There is something new to say (`report`). It has seconds: iOS gives about ten when it wakes the app.
    public var news: @MainActor () async -> Void = {}
    private var presence: Presence
    private var session: CLServiceSession?
    private var events: Task<Void, Never>?

    public init(file: URL) {
        self.file = KeptFile(file)
        presence = Presence()
        load()
    }

    /// Holding it asks iOS for "Always" (first "While Using", where it hasn't asked), while the app is in front and iOS
    /// still may.
    public static func askAlways() -> CLServiceSession { CLServiceSession(authorization: .always) }

    /// False before the first unlock: nothing is saved over what can't be read.
    @discardableResult private func load() -> Bool {
        if !isLoaded {
            do {
                presence = try file.read() ?? Presence()
                isLoaded = true
                presence.drop()
            } catch {}
        }
        return isLoaded
    }

    /// The person said yes and the hub listed these.
    public func start(_ regions: [Presence.Region], home: String?) async {
        guard load() else { return }
        presence.watch(regions)
        presence.home = home
        save()
        await resume()
    }

    /// iOS's questions, asked by the app: the session below has been seen to ask nothing by itself.
    public var ask: @MainActor () async -> Void = {}

    public func answered() async {
        guard session != nil else { return }
        await ask()
    }

    /// Watches what was kept. Does nothing when the person never said yes.
    public func resume() async {
        guard load(), !presence.regions.isEmpty else { return }
        if session == nil { session = Self.askAlways() }
        await keeper.match()
        let monitor = await opened()
        // (turned off meanwhile: nothing is listened for)
        if events == nil, !presence.regions.isEmpty {
            events = Task { [weak self] in
                do {
                    for try await event in await monitor.events { await self?.heard(event) }
                } catch {}
                // (to be opened again by the next resume; not after `stop`, which may already have a new one)
                if !Task.isCancelled { self?.events = nil }
            }
        }
    }

    /// A look while the app runs anyway, so that what was said doesn't run out.
    public func check() async {
        // (reached from a launch in the background too: only an app on screen was opened)
        await look(isOnScreen() ? .opened : .woken)
    }

    /// Whether the app is on screen: set by the app, and taken for not until it is.
    public var isOnScreen: @MainActor () -> Bool = { false }

    public func recheck() async { await look(.woken) }

    private func look(_ kind: Presence.Look) async {
        guard load(), !presence.regions.isEmpty, let fix = await Self.fix() else { return }
        presence.saw(fix, by: kind)
        // (the one who asked for the look sends it)
        save()
    }

    /// Turned off, paused or signed out.
    public func stop() async {
        events?.cancel()
        events = nil
        session = nil
        let mayBeWatched = !presence.regions.isEmpty || opening != nil
        // (forgotten before anything is waited for: what runs meanwhile finds nothing wanted)
        presence.forget()
        file.remove()
        guard mayBeWatched else { return }
        keeper.clear()
        await keeper.match()
    }

    private lazy var keeper = CircleKeeper(open: { [unowned self] in Monitored(monitor: await opened()) },
                                           wanted: { [unowned self] in presence.regions })

    /// Only one monitor of a name may be open.
    private var opening: Task<CLMonitor, Never>?

    private func opened() async -> CLMonitor {
        if opening == nil { opening = Task { await CLMonitor("SizeupRegions") } }
        return await opening!.value
    }

    private func heard(_ event: CLMonitor.Event) async {
        guard load() else { return }
        let inside: Bool? = switch event.state {
        case .satisfied: true
        case .unsatisfied: false
        default: nil
        }
        // When it happened, which can be before iOS got to wake the app.
        let now = Tap.now, ago = max(0, -event.date.timeIntervalSinceNow)
        let then = Tap(boot: now.boot, clock: now.clock - ago, wall: now.wall.addingTimeInterval(-ago))
        presence.heard(event.identifier, inside: inside, at: then)
        // Two firehouses' circles at once: a look tells them apart, where iOS can give one.
        if presence.isBetweenFirehouses, let fix = await Self.fix() { presence.heard(event.identifier, inside: inside, fix: fix, at: then) }
        await tell()
    }

    private func tell() async {
        save()
        await news()
    }

    public func report() -> Presence.Report? { presence.report() }

    private func save() {
        guard isLoaded else { return }
        presence.drop()
        try? file.write(presence)
    }

    /// One fix good enough to tell firehouses apart, or none within a few seconds.
    private static func fix() async -> Presence.Fix? {
        let reading = Task { () -> Presence.Fix? in
            do {
                for try await update in CLLocationUpdate.liveUpdates() {
                    if Task.isCancelled || update.authorizationDenied || update.authorizationDeniedGlobally { break }
                    if let place = update.location, place.horizontalAccuracy >= 0, place.horizontalAccuracy <= 50, place.timestamp.timeIntervalSinceNow > -60 {
                        return Presence.Fix(latitude: place.coordinate.latitude, longitude: place.coordinate.longitude, accuracy: place.horizontalAccuracy,
                                            speed: place.speed >= 0 ? place.speed : nil, age: max(0, -place.timestamp.timeIntervalSinceNow))
                    }
                }
            } catch {}
            return nil
        }
        let limit = Task {
            try? await Task.sleep(for: .seconds(5))
            reading.cancel()
        }
        defer { limit.cancel() }
        return await reading.value
    }
}

private struct Monitored: Circles {
    let monitor: CLMonitor

    func keys() async -> [String] { await monitor.identifiers }

    func holds(_ region: Presence.Region) async -> Bool {
        guard let circle = await monitor.record(for: region.key)?.condition as? CLMonitor.CircularGeographicCondition else { return false }
        return circle.center.latitude == region.latitude && circle.center.longitude == region.longitude && circle.radius == region.radius
    }

    func add(_ region: Presence.Region) async {
        let circle = CLMonitor.CircularGeographicCondition(center: CLLocationCoordinate2D(latitude: region.latitude, longitude: region.longitude), radius: region.radius)
        await monitor.add(circle, identifier: region.key, assuming: .unknown)
    }

    func remove(_ key: String) async { await monitor.remove(key) }
}
#endif
