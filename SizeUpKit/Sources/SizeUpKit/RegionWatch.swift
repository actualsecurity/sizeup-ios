#if os(iOS)
import CoreLocation
import Foundation

/// The CoreLocation side of `Presence`: asks iOS to watch the hub's circles and hands on what is to be sent. No
/// logic of its own. Nothing in the app creates one yet, and nothing is sent: the hub's side of the contract is not merged.
///
/// Call `start` or `resume` as soon as the app launches, also when iOS launched it for a region: the events wait for a
/// monitor of the same name. It needs "Always" and precise location, and both usage strings in Info.plist.
@MainActor
public final class RegionWatch {
    private let file: URL
    private let send: @Sendable (Presence.Report) async -> Void
    private var presence: Presence
    private var monitor: CLMonitor?
    private var session: CLServiceSession?
    private var events: Task<Void, Never>?

    /// `send` has seconds: iOS gives about ten when it wakes the app.
    public init(file: URL, send: @escaping @Sendable (Presence.Report) async -> Void) {
        (self.file, self.send) = (file, send)
        presence = (try? JSONDecoder().decode(Presence.self, from: Data(contentsOf: file))) ?? Presence()
    }

    /// The person said yes and the hub listed these.
    public func start(_ regions: [Presence.Region], home: String?) async {
        presence.watch(regions)
        presence.home = home
        save()
        await resume()
    }

    /// Watches what was kept. Does nothing when the person never said yes.
    public func resume() async {
        guard !presence.regions.isEmpty else { return }
        // (asks for "Always" when the app is in front and iOS still may)
        if session == nil { session = CLServiceSession(authorization: .always) }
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
                // (to be opened again by the next resume)
                self?.events = nil
            }
        }
    }

    /// A look while the app runs anyway, so that what was said doesn't run out.
    public func check() async {
        guard !presence.regions.isEmpty, let fix = await Self.fix() else { return }
        presence.saw(fix)
        await tell()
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
        try? FileManager.default.removeItem(at: file)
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
        if let report = presence.report() { await send(report) }
    }

    private func save() {
        // (readable while the phone is locked, after the first unlock: that is when iOS wakes the app)
        try? JSONEncoder().encode(presence).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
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
