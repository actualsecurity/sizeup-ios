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
    private var monitor: CLMonitor?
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

    /// Waits while iOS has its question for "Always" up. Not for ever: what it allows is looked at again anyway.
    public func answered() async {
        guard let session else { return }
        let manager = CLLocationManager()
        guard manager.authorizationStatus != .authorizedAlways || manager.accuracyAuthorization != .fullAccuracy else { return }
        let waiting = Task {
            // (the first word can be from before iOS has put the question up)
            try? await Task.sleep(for: .seconds(1))
            do {
                for try await word in session.diagnostics where !word.authorizationRequestInProgress { break }
            } catch {}
        }
        let limit = Task {
            try? await Task.sleep(for: .seconds(60))
            waiting.cancel()
        }
        await waiting.value
        limit.cancel()
    }

    /// Watches what was kept. Does nothing when the person never said yes.
    public func resume() async {
        guard load(), !presence.regions.isEmpty else { return }
        if session == nil { session = Self.askAlways() }
        let monitor = await opened()
        let wanted = Dictionary(presence.regions.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        for key in await monitor.identifiers {
            let condition = await monitor.record(for: key)?.condition as? CLMonitor.CircularGeographicCondition
            // (gone from the list, or moved: iOS starts over on it)
            if let region = wanted[key], let condition, condition.center.latitude == region.latitude,
               condition.center.longitude == region.longitude, condition.radius == region.radius { continue }
            await monitor.remove(key)
        }
        let watched = Set(await monitor.identifiers)
        // (iOS watches at most 20 for one app)
        for region in presence.regions.prefix(20) where !watched.contains(region.key) {
            let circle = CLMonitor.CircularGeographicCondition(center: CLLocationCoordinate2D(latitude: region.latitude, longitude: region.longitude), radius: region.radius)
            await monitor.add(circle, identifier: region.key, assuming: .unknown)
        }
        if events == nil {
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
        guard load(), !presence.regions.isEmpty, let fix = await Self.fix() else { return }
        presence.saw(fix)
        // (the one who asked for the look sends it)
        save()
    }

    /// Turned off, paused or signed out.
    public func stop() async {
        events?.cancel()
        events = nil
        session = nil
        if !presence.regions.isEmpty || monitor != nil {
            let monitor = await opened()
            for key in await monitor.identifiers { await monitor.remove(key) }
        }
        presence.forget()
        file.remove()
    }

    /// Only one monitor of a name may be open.
    private var opening: Task<CLMonitor, Never>?

    private func opened() async -> CLMonitor {
        if opening == nil { opening = Task { await CLMonitor("SizeupRegions") } }
        let monitor = await opening!.value
        self.monitor = monitor
        return monitor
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
                        return Presence.Fix(latitude: place.coordinate.latitude, longitude: place.coordinate.longitude, accuracy: place.horizontalAccuracy)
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
#endif
